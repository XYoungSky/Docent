import AppKit
import Observation
import PDFKit

struct ReaderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum ReaderPhase {
    case empty
    case loading(name: String)
    case converting(name: String, app: String)
    case ready(ReaderModel)
    case failed(name: String, message: String)
}

@MainActor
@Observable
final class AppModel {
    /// 应用里唯一的一份，创建时登记。设置、统计窗口和几个浮动面板不在 SwiftUI 的环境里，从这里拿。
    private(set) static var shared: AppModel?

    let settings = AppSettings()
    let library = CourseLibrary()
    let stats = StatsStore()
    let chat: ChatController
    /// 课堂录音（macOS 26+）。
    let lectures: LectureController
    private(set) var phase: ReaderPhase = .empty

    var selectedFile: URL? {
        didSet { if selectedFile != oldValue { openSelectedFile() } }
    }

    @ObservationIgnored let store = ChatStore()
    /// 打开过的课件，改名、挪位置后据此把数据改过去（`AppModel+Decks`）。
    @ObservationIgnored let registry = DeckRegistry()
    @ObservationIgnored private let tracker: StudyTracker
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// 打开课件后跳到这一页（从课堂录音的补充要点打开时）。
    @ObservationIgnored private var pendingPage: Int?
    @ObservationIgnored static let lastFileKey = "library.lastFile"

    init() {
        chat = ChatController(settings: settings, store: store, stats: stats)
        chat.onChange = { RoadmapWindow.shared.progressDidChange() }
        tracker = StudyTracker(stats: stats)
        tracker.isBusy = { [weak chat] in chat?.isStreaming ?? false }
        lectures = LectureController(settings: settings, stats: stats)
        lectures.onOrganized = { [weak self] in self?.refreshAnnotations() }
        lectures.context = { [weak self] in
            guard let self, let reader = self.reader else { return nil }
            return LectureController.Context(title: reader.title, coursePath: self.chat.course?.path,
                                             deckPath: reader.sourceURL.path, pages: reader.promptText?.pages ?? [])
        }
        Self.shared = self
        // 课件改了名、挪了位置的话，先把数据改过去，再打开上次的文件夹和课件
        relocateMovedDecks()
        registerKnownDecks()
        if let folder = library.recentFolders.first {
            library.open(folder)
            if let last = UserDefaults.standard.string(forKey: Self.lastFileKey),
               last.hasPrefix(folder.path), FileManager.default.fileExists(atPath: last) {
                selectedFile = URL(fileURLWithPath: last)
                openSelectedFile()
            }
        }
    }

    var reader: ReaderModel? {
        if case .ready(let reader) = phase { return reader }
        return nil
    }

    // MARK: - 课程文件夹

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = tr("选择课程文件夹", "Choose a course folder")
        panel.message = tr("仅读取，不修改任何文件", "Read-only; no files are modified")
        panel.prompt = tr("打开", "Open")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { openFolder(url) }
    }

    func openFolder(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            library.open(url)
        } else if CourseFileKind(fileExtension: url.pathExtension) != nil {
            // 拖入单个文件：打开它所在的文件夹并选中它
            library.open(url.deletingLastPathComponent())
            selectedFile = url
        }
    }

    // MARK: - 打开课件

    func reloadCurrent() {
        openSelectedFile()
    }

    private func openSelectedFile() {
        guard let url = selectedFile else { return }
        guard let kind = CourseFileKind(fileExtension: url.pathExtension), kind != .folder else { return }
        UserDefaults.standard.set(url.path, forKey: Self.lastFileKey)
        loadTask?.cancel()
        reader?.close()
        tracker.close()

        let name = url.lastPathComponent
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 没有对话的课件可能是挪过位置的：先把以前的数据接上（要在转换、读对话之前）
                await self.prepareToOpen(url)
                guard !Task.isCancelled else { return }
                var pdfURL = url
                if kind.needsConversion {
                    if let cached = DocumentConverter.cachedPDF(for: url) {
                        pdfURL = cached
                    } else {
                        self.phase = .converting(name: name, app: DocumentConverter.officeAppName(for: kind))
                        pdfURL = try await DocumentConverter.shared.pdf(for: url, kind: kind)
                    }
                } else {
                    self.phase = .loading(name: name)
                }
                guard !Task.isCancelled else { return }

                guard let document = PDFDocument(url: pdfURL) else {
                    throw ReaderError(tr("无法读取此 PDF，文件可能已损坏。", "Can't read this PDF; it may be damaged."))
                }
                if document.isLocked && !document.unlock(withPassword: "") {
                    throw ReaderError(tr("暂不支持有密码的 PDF。", "Password-protected PDFs aren't supported."))
                }
                let thread = self.store.load(for: url)
                let initialPage = self.pendingPage ?? thread.lastPage ?? 1
                self.pendingPage = nil
                let reader = ReaderModel(sourceURL: url, pdfURL: pdfURL, kind: kind,
                                         document: document, initialPage: initialPage)
                reader.onPageChange = { [weak self] page in
                    self?.chat.pageDidChange(page)
                    self?.tracker.pageViewed(page)
                    RoadmapWindow.shared.progressDidChange()
                }
                self.phase = .ready(reader)
                self.refreshAnnotations()
                // 课程说明按课程文件夹保存：属于打开过的课程文件夹时用它，否则用课件所在的文件夹
                let course = DeckLocation(path: thread.sourcePath, roots: self.library.courseRoots).course
                self.chat.attach(reader: reader, thread: thread, course: course)
                self.tracker.open(deck: thread.sourcePath, page: reader.currentPage)
                reader.startTextExtraction()
                RoadmapWindow.shared.deckDidChange()
            } catch {
                guard !Task.isCancelled else { return }
                self.chat.detach()
                self.phase = .failed(name: name, message: error.localizedDescription)
                RoadmapWindow.shared.deckDidChange()
            }
        }
    }

    /// 从统计窗口等处打开某份课件。
    func openDeck(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let root = library.rootURL, url.path.hasPrefix(root.path + "/") {
            selectedFile = url
        } else {
            openFolder(url)
        }
    }

    /// 打开某份课件并跳到某页；已经打开时直接翻过去。
    func open(deck url: URL, page: Int) {
        if let reader, reader.sourceURL.standardizedFileURL == url.standardizedFileURL {
            reader.pdf.go(to: page)
            return
        }
        guard FileManager.default.fileExists(atPath: url.path), selectedFile?.standardizedFileURL != url.standardizedFileURL else { return }
        pendingPage = page
        openDeck(url)
    }

    // MARK: - 课堂录音的批注

    /// 按设置在打开的课件上显示（或去掉）录音整理出的批注。整理完、删除录音、切换开关后调用。
    func refreshAnnotations() {
        guard let reader else { return }
        guard LectureController.isSupported, settings.showLectureAnnotations else {
            LectureAnnotations.remove(from: reader.document)
            return
        }
        LectureAnnotations.apply(LectureAnnotations.items(for: reader.sourceURL, store: .shared), to: reader.document)
    }

    /// 导出一份带录音批注的 PDF（原文件不变）。
    func exportAnnotatedPDF() {
        guard let reader else { return }
        let items = LectureAnnotations.items(for: reader.sourceURL, store: .shared)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = reader.title + tr("（带录音批注）", " (with lecture notes)") + ".pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try LectureAnnotations.exportCopy(of: reader.pdfURL, items: items, to: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    func openInDefaultApp() {
        guard let url = selectedFile else { return }
        NSWorkspace.shared.open(url)
    }
}
