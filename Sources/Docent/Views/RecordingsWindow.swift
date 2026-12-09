import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 「课堂录音」窗口：录音列表、回放、转写。和路线图一样是单独的浮动面板。
@MainActor
final class RecordingsWindow: NSObject {
    static let shared = RecordingsWindow()

    private var panel: FloatingPanel?
    private var webView: PanelWebView?
    private var isReady = false
    private var selected: String?
    private let player = RecordingPlayer()
    private var ticker: Timer?
    private let store = RecordingStore.shared
    /// 分组折叠、列表收起只在网页载入后的第一次 setList 里带上，之后以网页为准：
    /// 录音时每秒都会 setList，一直带着的话，网页刚改、这边还没收到时会被旧值改回去。
    private var layoutSent = false

    private static let collapsedGroupsKey = "recordings.collapsedGroups"
    private static let listHiddenKey = "recordings.listHidden"
    /// 右侧的录音问答开着没有（v2.3）。
    private static let chatOpenKey = "recordings.chatOpen"

    private var split: RecordingsSplitView?
    /// 录音问答的面板：第一次打开时建，收起后留着，再打开时复用。
    private var chatHost: NSView?
    private var chatOpen: Bool { UserDefaults.standard.bool(forKey: Self.chatOpenKey) }

    /// 录音问答（v2.3）。要用到设置和统计，应用模型建好之后才有。
    private lazy var lectureChat: LectureChatController? = {
        guard let model = AppModel.shared else { return nil }
        let chat = LectureChatController(settings: model.settings, stats: model.stats, store: store)
        chat.onSeek = { [weak self] time in self?.player.seek(to: time, thenPlay: true) }
        chat.playbackTime = { [weak self] in
            guard let self, let id = self.selected, self.player.recordingID == id else { return nil }
            return self.player.state.time
        }
        chat.onOpenPage = { path, page in
            AppModel.shared?.open(deck: URL(fileURLWithPath: path), page: page)
            NSApp.mainWindow?.makeKeyAndOrderFront(nil)
        }
        return chat
    }()

    private var lectures: LectureController? { AppModel.shared?.lectures }

    var isVisible: Bool { panel?.isVisible ?? false }

    override init() {
        super.init()
        player.onChange = { [weak self] state in
            self?.send("Recordings.setPlayback", ["time": state.time, "playing": state.playing, "rate": state.rate])
        }
    }

    /// - Parameter time: 打开后跳到这一条录音的这个时间（点课件上的批注时）。
    func show(select id: String? = nil, at time: Double? = nil) {
        let panel = self.panel ?? makePanel()
        if let id { selected = id }
        if !panel.isVisible { place(panel) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)
        reload()
        if let time { player.seek(to: time, thenPlay: false) }
        startTicker()
    }

    /// 录音开始 / 停止、分段录完、转写完一段之后。
    func recordingsDidChange() {
        guard isVisible else { return }
        reload()
    }

    func captionsDidChange() {
        guard isVisible, let lectures, lectures.isRecording, selected == lectures.recorder.recording?.id else { return }
        send("Recordings.setLive", ["text": lectures.captionFinal, "volatile": lectures.captionVolatile])
    }

    // MARK: - 内容

    private func status(of recording: Recording) -> RecordingsPayload.Status {
        if let lectures, lectures.isRecording, lectures.recorder.recording?.id == recording.id { return .recording }
        if lectures?.importing[recording.id] != nil { return .importing }
        if lectures?.transcription.isBusy(with: recording.id) == true { return .transcribing }
        return .ready
    }

    private func reload() {
        let recordings = sendList()
        guard let recording = recordings.first(where: { $0.id == selected }) else {
            player.stop()
            lectureChat?.show(nil, blocked: nil)
            return
        }
        sendDetail(recording)
    }

    /// 上次从磁盘读出的录音和其中整理过的。录音时每秒只是更新时长，用它就够了，不用每秒在主线程上
    /// 把所有录音的清单和整理结果都读一遍；录音开始、切段、转写完、整理完这些时候会重新读（`reload`）。
    private var listCache: (recordings: [Recording], organized: Set<String>)?

    /// - Parameter reading: false 时用上次读出的列表（每秒的时长刷新）。
    @discardableResult
    private func sendList(reading: Bool = true) -> [Recording] {
        let cache: (recordings: [Recording], organized: Set<String>)
        if !reading, let listCache {
            cache = listCache
        } else {
            let all = store.all()
            cache = (all, Set(all.map(\.id).filter { store.organized($0) != nil }))
            listCache = cache
        }
        let recordings = cache.recordings
        if selected == nil || !recordings.contains(where: { $0.id == selected }) { selected = recordings.first?.id }
        let elapsed = lectures?.recorder.elapsed
        var payload: [String: Any] = [
            "lang": Localizer.shared.code,
            "selected": selected.map { $0 as Any } ?? NSNull(),
            // 空状态的提示里显示当前的录音快捷键（可以在设置里改，也可以清掉）
            "recordShortcut": ShortcutStore.shared.label(for: .record).map { $0 as Any } ?? NSNull(),
            "chatOpen": chatOpen,
            "items": recordings.map { recording in
                let status = status(of: recording)
                return RecordingsPayload.item(recording, status: status, elapsed: status == .recording ? elapsed : nil,
                                              organized: cache.organized.contains(recording.id),
                                              progress: lectures?.importing[recording.id])
            },
        ]
        if !layoutSent, isReady {
            layoutSent = true
            payload["collapsedGroups"] = UserDefaults.standard.stringArray(forKey: Self.collapsedGroupsKey) ?? []
            payload["listHidden"] = UserDefaults.standard.bool(forKey: Self.listHiddenKey)
        }
        send("Recordings.setList", payload)
        return recordings
    }

    private func sendDetail(_ recording: Recording) {
        let status = status(of: recording)
        let queued = Set(recording.segments.map(\.index).filter { index in
            lectures?.transcription.pending.contains { $0.recording == recording.id && $0.segment == index } == true
                || lectures?.transcription.current == TranscriptionQueue.Job(recording: recording.id, segment: index)
        })
        var live: (String, String)?
        var duration: Double?
        if status == .recording, let lectures {
            live = (lectures.captionFinal, lectures.captionVolatile)
            duration = lectures.recorder.elapsed
        }
        var failures: [Int: String] = [:]
        for (job, error) in lectures?.transcription.failures ?? [:] where job.recording == recording.id { failures[job.segment] = error }
        let lines = store.transcript(recording.id)
        lectureChat?.show(recording, blocked: chatBlocked(status: status, hasTranscript: !lines.isEmpty))
        var payload = RecordingsPayload.detail(recording, lines: lines, status: status,
                                               queued: queued, failures: failures, duration: duration, live: live,
                                               progress: lectures?.importing[recording.id])
        if let result = store.organized(recording.id) { payload["supplements"] = RecordingsPayload.supplements(result) }
        if let corrections = store.corrections(recording.id) {
            payload["corrections"] = corrections.lines.map { ["segment": $0.segment, "start": $0.start, "text": $0.text] as [String: Any] }
        }
        if let state = lectures?.organizing[recording.id] {
            payload["organize"] = RecordingsPayload.organize(state, recordedDeck: recording.deckPath)
        }
        send("Recordings.showDetail", payload)
        // 录音中、导入中的分段还在增加，先不回放
        player.load(status == .recording || status == .importing ? nil : recording, store: store)
    }

    /// 录音问答现在为什么不能提问：录音、导入、转写还没完成时转写还在变，系统提示没法保持不变。
    private func chatBlocked(status: RecordingsPayload.Status, hasTranscript: Bool) -> String? {
        switch status {
        case .recording: tr("正在录音。录音结束、转写完成后可以就这节课提问。", "Recording. You can ask about it once it’s transcribed.")
        case .importing: tr("正在导入。转写完成后可以就这节课提问。", "Importing. You can ask about it once it’s transcribed.")
        case .transcribing: tr("正在转写。转写完成后可以就这节课提问。", "Transcribing. You can ask about it once that finishes.")
        case .ready:
            if !hasTranscript {
                tr("这条录音没有转写内容，无法提问。", "This recording has no transcript to ask about.")
            } else if AppModel.shared?.settings.canRequest(.lectureChat) != true {
                tr("尚未设置 API Key，请在「设置 → 模型」中填写。", "No API key. Add one in Settings → Model.")
            } else {
                nil
            }
        }
    }

    /// 录音时每秒更新一次列表里的时长。
    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if self.lectures?.isRecording == true { self.sendList(reading: false) }
            }
        }
    }

    // MARK: - 操作

    private func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        let id = dict["id"] as? String ?? selected
        switch type {
        case "ready":
            isReady = true
            layoutSent = false
            reload()
        case "layout":
            if let groups = dict["collapsedGroups"] as? [String] { UserDefaults.standard.set(groups, forKey: Self.collapsedGroupsKey) }
            if let hidden = dict["listHidden"] as? Bool { UserDefaults.standard.set(hidden, forKey: Self.listHiddenKey) }
        case "select":
            selected = id
            reload()
        case "play": player.play()
        case "pause": player.pause()
        case "seek":
            if let time = (dict["time"] as? NSNumber)?.doubleValue {
                player.seek(to: time, thenPlay: (dict["play"] as? Bool) == true)
            }
        case "rate":
            if let rate = (dict["rate"] as? NSNumber)?.floatValue { player.setRate(rate) }
        case "organize":
            if let id { lectures?.organize(id) }
        case "organizeConfirm":
            if let id, let paths = dict["decks"] as? [String] { lectures?.confirmOrganize(id, decks: paths) }
        case "organizeCancel":
            if let id { lectures?.cancelOrganize(id) }
        case "openPage":
            if let deck = dict["deck"] as? String, let page = (dict["page"] as? NSNumber)?.intValue {
                AppModel.shared?.open(deck: URL(fileURLWithPath: deck), page: page)
                NSApp.mainWindow?.makeKeyAndOrderFront(nil)
            }
        case "rename": if let id { rename(id) }
        case "suggestTitle": if let id { rename(id, suggest: true) }
        case "editTags": if let id { editTags(id) }
        case "reveal": if let id { NSWorkspace.shared.activateFileViewerSelecting([store.folder(id)]) }
        case "exportAudio": if let id { exportAudio(id) }
        case "exportTab": if let id { exportTab(id, tab: dict["tab"] as? String ?? "transcript") }
        case "delete": if let id { delete(id) }
        case "import": chooseImport()
        case "toggleChat": setChatOpen(!chatOpen)
        case "retranscribe": if let id { retranscribe(id) }
        default: break
        }
    }

    /// - Parameter suggest: 打开后马上让 AI 推荐标题（从「更多」菜单的「AI 推荐标题」进来时）。
    private func rename(_ id: String, suggest: Bool = false) {
        guard let recording = store.load(id), let panel else { return }
        let alert = NSAlert()
        alert.messageText = tr("重命名录音", "Rename Recording")
        alert.addButton(withTitle: tr("好", "OK"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        // 有转写、录音和导入都结束了才能推荐
        let canSuggest = status(of: recording) != .recording && status(of: recording) != .importing
            && !store.transcript(id).isEmpty
        let accessory = TitleSuggestionView(title: recording.title, canSuggest: canSuggest) { [weak self] in
            guard let lectures = self?.lectures else { throw CancellationError() }
            return try await lectures.suggestTitles(id)
        }
        let field = accessory.field
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = field
        if suggest, canSuggest { accessory.suggest() }
        alert.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                accessory.cancel()
                let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard response == .alertFirstButtonReturn, !title.isEmpty, let self else { return }
                // 存不上时标题保持原样；重新载入后列表显示的就是实际保存的标题
                _ = try? self.store.update(id) { $0.title = title }
                self.reload()
            }
        }
    }

    private func editTags(_ id: String) {
        guard let recording = store.load(id), let panel else { return }
        let alert = NSAlert()
        alert.messageText = tr("编辑标签", "Edit Tags")
        alert.informativeText = tr("以逗号分隔。第一个标签用于分组，通常为课程编号。", "Separate with commas. The first tag is used for grouping, usually the course code.")
        alert.addButton(withTitle: tr("好", "OK"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        let field = NSTextField(string: recording.displayTags.joined(separator: ", "))
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                let tags = Recording.parseTags(field.stringValue)
                _ = try? self.store.update(id) { $0.tags = tags }
                self.reload()
            }
        }
    }

    /// 导出当前标签页：转写、纠正版是文本，补充要点、课程安排是 Markdown。
    private func exportTab(_ id: String, tab: String) {
        guard let recording = store.load(id), let panel else { return }
        let suffix: String
        let content: () -> String?
        switch tab {
        case "corrected":
            suffix = tr("纠正版", "Corrected") + ".txt"
            content = { [store] in
                store.corrections(id).map { RecordingsPayload.text(recording, lines: store.transcript(id), corrections: $0) }
            }
        case "supplements", "arrangements":
            let kind: LectureOrganizer.Supplement.Kind = tab == "supplements" ? .supplement : .arrangement
            suffix = (kind == .supplement ? tr("补充要点", "Supplements") : tr("课程安排", "Course arrangements")) + ".md"
            content = { [store] in
                store.organized(id).map { RecordingsPayload.markdown(recording, items: $0.supplements, kind: kind) }
            }
        default:
            suffix = tr("转写", "Transcript") + ".txt"
            content = { [store] in RecordingsPayload.text(recording, lines: store.transcript(id)) }
        }
        guard content() != nil else {
            send("Recordings.toast", tr("暂无可导出的内容，请先进行 AI 整理", "Nothing to export. Organize the lecture first."))
            return
        }
        let save = NSSavePanel()
        save.nameFieldStringValue = "\(recording.title) - \(suffix)"
        save.allowedContentTypes = [suffix.hasSuffix(".md") ? UTType(filenameExtension: "md") ?? .plainText : .plainText]
        save.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = save.url, let self, let text = content() else { return }
                do {
                    try text.write(to: url, atomically: true, encoding: .utf8)
                    self.send("Recordings.toast", tr("已导出", "Exported"))
                } catch {
                    self.send("Recordings.toast", error.localizedDescription)
                }
            }
        }
    }

    private func exportAudio(_ id: String) {
        guard let recording = store.load(id), let panel, status(of: recording) != .recording else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = recording.title + ".m4a"
        save.allowedContentTypes = [.mpeg4Audio]
        save.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = save.url, let self else { return }
                let urls = recording.playable.map { self.store.segmentURL(recording, $0.index) }
                self.send("Recordings.toast", tr("正在导出…", "Exporting…"))
                Task {
                    do {
                        let composition = try await RecordingPlayer.compose(urls)
                        try await RecordingPlayer.export(composition, to: url)
                        self.send("Recordings.toast", tr("已导出", "Exported"))
                    } catch {
                        self.send("Recordings.toast", tr("导出失败：", "Export failed: ") + error.localizedDescription)
                    }
                }
            }
        }
    }

    /// 选择要导入的音频文件（可以多选），归到当前打开的课程文件夹。
    func chooseImport() {
        guard let lectures else { return }
        show()
        let open = NSOpenPanel()
        open.allowedContentTypes = AudioImporter.contentTypes
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        open.message = tr("选择要导入的录音（音频或视频文件）", "Choose recordings to import (audio or video files)")
        open.prompt = tr("导入", "Import")
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            lectures.importAudio(open.urls)
        }
        if let panel { open.beginSheetModal(for: panel, completionHandler: handle) } else { handle(open.runModal()) }
    }

    private func retranscribe(_ id: String) {
        guard let recording = store.load(id), let panel, let lectures, let settings = AppModel.shared?.settings else { return }
        guard status(of: recording) == .ready else {
            send("Recordings.toast", tr("录音、导入或转写完成后才能重新转写", "Available after recording, import and transcription finish"))
            return
        }
        let engine: String = switch settings.transcriptionEngine {
        case .speech: tr("标准", "Standard")
        case .dictation: tr("听写", "Dictation")
        case .whisper: WhisperModel.isDownloaded ? "Whisper" : tr("标准（Whisper 模型未下载）", "Standard (Whisper model not downloaded)")
        }
        let alert = NSAlert()
        alert.messageText = tr("重新转写“\(recording.title)”？", "Re-transcribe “\(recording.title)”?")
        alert.informativeText = tr("将使用「\(engine)」重新转写，现有的转写和纠正版会被替换。",
                                   "It will be transcribed again with \(engine). The current transcript and corrected version will be replaced.")
        alert.addButton(withTitle: tr("重新转写", "Re-transcribe"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        alert.beginSheetModal(for: panel) { response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                lectures.retranscribe(id)
            }
        }
    }

    func toast(_ message: String) {
        send("Recordings.toast", message)
    }

    private func delete(_ id: String) {
        guard let recording = store.load(id), let panel else { return }
        switch status(of: recording) {
        case .recording:
            send("Recordings.toast", tr("录音进行中，停止后方可删除", "Stop recording before deleting."))
            return
        case .importing:
            send("Recordings.toast", tr("正在导入，完成后方可删除", "Wait for the import to finish before deleting."))
            return
        default:
            break
        }
        let alert = NSAlert()
        alert.messageText = tr("删除“\(recording.title)”？", "Delete “\(recording.title)”?")
        alert.informativeText = tr("录音、转写和整理结果将被删除，且无法恢复。", "The audio, transcript and organized results will be deleted. This cannot be undone.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: tr("删除", "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: tr("取消", "Cancel"))
        alert.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                if self.player.recordingID == id { self.player.stop() }
                if self.lectures?.organizing[id] != nil { self.lectures?.cancelOrganize(id) }
                self.lectureChat?.forget(id)
                try? self.store.delete(id)
                if self.selected == id { self.selected = nil }
                self.reload()
                AppModel.shared?.refreshAnnotations()
            }
        }
    }

    // MARK: - 窗口

    private static let minSize = NSSize(width: 640, height: 440)

    private func makePanel() -> FloatingPanel {
        let size = NSSize(width: 940, height: 660)
        let webView = PanelWebView.make(size: size, handler: "recordings") { [weak self] body in self?.receive(body) }
        let split = RecordingsSplitView(list: webView)
        let panel = FloatingPanel.make(size: size, minSize: Self.minSize, title: tr("课堂录音", "Lectures"),
                                       background: Theme.panelNSColor, content: split)
        self.split = split
        panel.onClose = { [weak self] in
            self?.player.pause()
            self?.ticker?.invalidate()
            self?.ticker = nil
        }

        self.panel = panel
        self.webView = webView
        webView.loadWebPage("recordings.html")
        if chatOpen { showChat(focus: false) }
        return panel
    }

    // MARK: - 录音问答（v2.3）

    private func setChatOpen(_ open: Bool) {
        UserDefaults.standard.set(open, forKey: Self.chatOpenKey)
        if open { showChat(focus: true) } else { hideChat() }
        sendList(reading: false)
    }

    private func showChat(focus: Bool) {
        guard let split, let panel, let chat = lectureChat else { return }
        let host = chatHost ?? NSHostingView(rootView: LectureChatPane(chat: chat, bridge: chat.prepareWeb()) { [weak self] in
            self?.setChatOpen(false)
        })
        chatHost = host
        // 窗口不够宽时往两边加宽，录音那边不被挤窄
        let needed = split.widthWithPane
        panel.minSize = NSSize(width: RecordingsSplitView.listMinWidth + RecordingsSplitView.paneMinWidth + split.dividerThickness,
                               height: Self.minSize.height)
        if panel.frame.width < needed {
            var frame = panel.frame
            let visible = panel.screen?.visibleFrame ?? frame
            frame.size.width = min(needed, visible.width)
            frame.origin.x = min(max(frame.origin.x - (frame.width - panel.frame.width) / 2, visible.minX), visible.maxX - frame.width)
            panel.setFrame(frame, display: true, animate: panel.isVisible)
        }
        split.showPane(host)
        if focus { chat.requestFocus() }
    }

    private func hideChat() {
        split?.hidePane()
        panel?.minSize = Self.minSize
        panel?.makeFirstResponder(webView)
    }

    /// 第一次打开放在主窗口中间偏右；之后记住用户放的位置。
    private func place(_ panel: FloatingPanel) {
        panel.placeBesideMainWindow(autosaveName: "RecordingsWindow", width: 940, heightFraction: 0.78)
    }

    private func send(_ function: String, _ payload: Any) {
        guard isReady else { return }
        webView?.callFunction(function, [payload], log: "recordings")
    }
}
