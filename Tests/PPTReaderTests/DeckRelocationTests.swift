import Foundation
import Testing
@testable import PPTReader

/// 课件改名、挪了位置以后数据跟过去：推出文件夹的变化、登记和找新位置、各个存储的迁移。
@Suite("课件改名、移动后数据跟着走")
@MainActor
struct DeckRelocationTests {
    /// 一个临时文件夹，测试结束删掉。
    private final class Sandbox {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("DeckRelocation-\(UUID().uuidString)", isDirectory: true)
                .resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func url(_ relative: String) -> URL { root.appendingPathComponent(relative).standardizedFileURL }

        @discardableResult
        func write(_ relative: String, _ content: String = "deck") throws -> URL {
            let url = url(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
            return url
        }

        func move(_ from: String, _ to: String) throws {
            let target = url(to)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url(from), to: target)
        }
    }

    // MARK: - 推出文件夹的变化

    @Test("文件夹的变化：去掉相同的结尾；只是改文件名、推到根目录时没有")
    func folderMove() {
        typealias M = PathRemap.FolderMove
        // 子文件夹改名
        #expect(PathRemap.folderMove(from: "/u/Y3/SOE201/Tutorial/Lab07/Note.pdf", to: "/u/Y3/SOE201/Lab/Lab07/Note.pdf")
                == M(old: "/u/Y3/SOE201/Tutorial", new: "/u/Y3/SOE201/Lab"))
        // 整个课程文件夹挪到别处
        #expect(PathRemap.folderMove(from: "/u/Downloads/ADS205/L1.pdf", to: "/u/Courses/ADS205/L1.pdf")
                == M(old: "/u/Downloads", new: "/u/Courses"))
        // 课程文件夹改名
        #expect(PathRemap.folderMove(from: "/u/ADS205/L1.pdf", to: "/u/ADS205-Fall/L1.pdf") == M(old: "/u/ADS205", new: "/u/ADS205-Fall"))
        // 文件夹和文件名都改了：比较所在的文件夹
        #expect(PathRemap.folderMove(from: "/u/A/old.pdf", to: "/u/B/new.pdf") == M(old: "/u/A", new: "/u/B"))
        // 只是在同一个文件夹里改名
        #expect(PathRemap.folderMove(from: "/u/A/Lecture 9.pdf", to: "/u/A/Lecture09.pdf") == nil)
        // 推出来是根目录的不要
        #expect(PathRemap.folderMove(from: "/a.pdf", to: "/b/a.pdf") == nil)
    }

    @Test("推出来的文件夹移动只在旧路径不存在、新路径存在时套用；确定的文件移动直接套用")
    func remapRules() {
        let existing: Set<String> = ["/u/Lab/L2.pdf", "/u/Lab", "/u/Lab/sub", "/u/Tutorial/kept.pdf"]
        var remap = PathRemap()
        remap.exists = { existing.contains($0) }
        remap.add(file: "/u/Tutorial/L1.pdf", to: "/u/Lab/L1.pdf")
        #expect(remap.file("/u/Tutorial/L1.pdf") == "/u/Lab/L1.pdf")
        #expect(remap.file("/u/Tutorial/L2.pdf") == "/u/Lab/L2.pdf")     // 同一文件夹里的其他课件
        #expect(remap.file("/u/Tutorial/kept.pdf") == nil)               // 原地还在：只挪了一部分
        #expect(remap.file("/u/Tutorial/gone.pdf") == nil)               // 新位置也没有
        #expect(remap.file("/u/TutorialX/L2.pdf") == nil)                // 名字前缀相同的另一个文件夹
        #expect(remap.folder("/u/Tutorial") == "/u/Lab")
        #expect(remap.folder("/u/Tutorial/sub") == "/u/Lab/sub")
        #expect(remap.folder("/u/Other") == nil)
        #expect(PathRemap().isEmpty)
    }

    // MARK: - 登记和找新位置

    @Test("内容指纹：内容相同、路径不同时相同；改一个字节就不同；大小文件都能算")
    func contentKey() throws {
        let box = try Sandbox()
        let small = try box.write("a/small.pdf", "hello")
        let copy = try box.write("b/copy.pdf", "hello")
        #expect(DeckRegistry.contentKey(of: small) == DeckRegistry.contentKey(of: copy))
        let other = try box.write("c/other.pdf", "hellp")
        #expect(DeckRegistry.contentKey(of: small) != DeckRegistry.contentKey(of: other))
        #expect(DeckRegistry.contentKey(of: box.url("missing.pdf")) == nil)

        // 3 MB：只看开头和结尾各 1 MB，中间改了不影响，结尾改了就不同
        var bytes = Data(repeating: 7, count: 3 << 20)
        let big = box.url("big.pdf")
        try bytes.write(to: big)
        let key = try #require(DeckRegistry.contentKey(of: big))
        #expect(key.hasPrefix("\(3 << 20)-"))
        bytes[bytes.count - 1] = 8
        try bytes.write(to: big)
        #expect(DeckRegistry.contentKey(of: big) != key)
    }

    @Test("书签：改名、换文件夹后找得到新位置；挪进废纸篓的不算；登记读写一致")
    func bookmarks() throws {
        let box = try Sandbox()
        let registryFile = box.url("Decks.json")
        let registry = DeckRegistry(fileURL: registryFile)
        let renamed = try box.write("course/Lecture 9.pdf")
        let trashed = try box.write("course/Old.pdf")
        let kept = try box.write("course/Kept.pdf")
        for url in [renamed, trashed, kept] { registry.register(url) }
        registry.waitForPendingWrites()
        #expect(DeckRegistry(fileURL: registryFile).entries.keys.sorted() == registry.entries.keys.sorted())

        try box.move("course/Lecture 9.pdf", "course-2/Lecture09.pdf")
        try box.move("course/Old.pdf", ".Trash/Old.pdf")
        let moves = registry.movedByBookmark()
        #expect(moves.count == 1)
        #expect(moves.first?.old == renamed.path)
        #expect(moves.first?.new == box.url("course-2/Lecture09.pdf").path)
    }

    @Test("内容指纹找原位置：原路径不存在、指纹唯一时才算")
    func missingByContent() throws {
        let box = try Sandbox()
        let registry = DeckRegistry(fileURL: box.url("Decks.json"))
        let gone = box.url("a/gone.pdf"), alsoGone = box.url("b/gone.pdf"), here = try box.write("c/here.pdf")
        registry.register(gone, contentKey: "k1", fingerprint: "f")
        registry.register(here, contentKey: "k2", fingerprint: "f")
        #expect(registry.missing(withContentKey: "k1") == gone.path)
        #expect(registry.missing(withContentKey: "k2") == nil)   // 原文件还在：是复制，不迁移
        registry.register(alsoGone, contentKey: "k1", fingerprint: "f")
        #expect(registry.missing(withContentKey: "k1") == nil)   // 两份都对得上，拿不准
    }

    // MARK: - 迁移

    @Test("对话挪到新路径下；新路径已经有对话时两份都留着")
    func chats() throws {
        let box = try Sandbox()
        let directory = box.url("Chats")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ChatStore(directory: directory)
        func thread(_ path: String, _ text: String) -> ChatThread {
            ChatThread(sourcePath: path, messages: [ChatMessage(role: .user, content: text)], lastPage: 3)
        }
        store.save(thread("/c/old.pdf", "moved"))
        store.save(thread("/c/clash.pdf", "old clash"))
        store.save(thread("/d/clash.pdf", "new clash"))
        var remap = PathRemap()
        remap.exists = { _ in false }
        remap.add(file: "/c/old.pdf", to: "/d/new.pdf")
        remap.add(file: "/c/clash.pdf", to: "/d/clash.pdf")
        #expect(store.relocate(using: remap) == 1)

        let moved = store.load(for: URL(fileURLWithPath: "/d/new.pdf"))
        #expect(moved.sourcePath == "/d/new.pdf")
        #expect(moved.messages.map(\.content) == ["moved"])
        #expect(moved.lastPage == 3)
        #expect(!store.hasThread(for: URL(fileURLWithPath: "/c/old.pdf")))
        #expect(store.load(for: URL(fileURLWithPath: "/d/clash.pdf")).messages.map(\.content) == ["new clash"])
        #expect(store.hasThread(for: URL(fileURLWithPath: "/c/clash.pdf")))
        #expect(Set(ChatStore.sourcePaths(in: directory)) == ["/d/new.pdf", "/c/clash.pdf", "/d/clash.pdf"])
    }

    @Test("统计：每天的记录挪到新路径下，同一天两边都有时合并")
    func stats() throws {
        let box = try Sandbox()
        let file = box.url("Stats.json")
        try JSONEncoder().encode(StatsLog()).write(to: file)   // 有文件就不会去补录对话
        let stats = StatsStore(fileURL: file)
        let day = Date(timeIntervalSince1970: 1_750_000_000)
        stats.addStudyTime(60, deck: "/c/old.pdf", at: day)
        stats.notePage(2, deck: "/c/old.pdf", at: day)
        stats.addStudyTime(30, deck: "/d/new.pdf", at: day)
        stats.notePage(5, deck: "/d/new.pdf", at: day)
        stats.addStudyTime(10, deck: "/c/old.pdf", at: day.addingTimeInterval(86_400 * 3))
        var remap = PathRemap()
        remap.exists = { _ in false }
        remap.add(file: "/c/old.pdf", to: "/d/new.pdf")
        stats.relocate(using: remap)
        #expect(stats.deckPaths == ["/d/new.pdf"])
        let merged = try #require(stats.log.days[StatsLog.key(for: day)]?.decks["/d/new.pdf"])
        #expect(merged.seconds == 90)
        #expect(merged.pages == [2, 5])
        #expect(stats.log.days[StatsLog.key(for: day.addingTimeInterval(86_400 * 3))]?.decks["/d/new.pdf"]?.seconds == 10)
    }

    @Test("课程说明跟着课程文件夹走；新位置已有说明时保留新的")
    func courseNotes() {
        let name = "PPTReaderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.setCourseNotes("期末占 60%", for: URL(fileURLWithPath: "/u/Tutorial"))
        settings.setCourseNotes("旧的", for: URL(fileURLWithPath: "/u/Old"))
        settings.setCourseNotes("新的", for: URL(fileURLWithPath: "/u/New"))
        var remap = PathRemap()
        remap.exists = { ["/u/Lab", "/u/Lab/x.pdf", "/u/New", "/u/New/y.pdf"].contains($0) }
        remap.add(file: "/u/Tutorial/x.pdf", to: "/u/Lab/x.pdf")
        remap.add(file: "/u/Old/y.pdf", to: "/u/New/y.pdf")
        settings.relocateCourseNotes(using: remap)
        #expect(settings.courseNotes(for: URL(fileURLWithPath: "/u/Lab")) == "期末占 60%")
        #expect(settings.courseNotes(for: URL(fileURLWithPath: "/u/Tutorial")) == "")
        #expect(settings.courseNotes(for: URL(fileURLWithPath: "/u/New")) == "新的")
        #expect(AppSettings(defaults: defaults).courseNotes(for: URL(fileURLWithPath: "/u/Lab")) == "期末占 60%")
    }

    @Test("录音：课程文件夹、课件、相关课件和整理结果里的课件都改过去，批注对得上")
    func recordings() throws {
        let box = try Sandbox()
        let store = RecordingStore(root: box.url("Recordings"))
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        let recording = try store.create(title: "W12", coursePath: "/u/Tutorial", deckPath: "/u/Tutorial/L1.pdf",
                                         locale: "en_US", bitRate: 32_000)
        let supplement = LectureOrganizer.Supplement(kind: .supplement, deck: "/u/Tutorial/L1.pdf", page: 2, point: "p", quote: "q", time: 5)
        try store.saveOrganized(.init(decks: ["/u/Tutorial/L1.pdf", "/u/Other.pdf"], supplements: [supplement], createdAt: Date()),
                                for: recording.id)
        var remap = PathRemap()
        remap.exists = { ["/u/Lab", "/u/Lab/L1.pdf"].contains($0) }
        remap.add(file: "/u/Tutorial/L1.pdf", to: "/u/Lab/L1.pdf")
        store.relocate(using: remap)

        let saved = try #require(store.load(recording.id))
        #expect(saved.coursePath == "/u/Lab")
        #expect(saved.deckPath == "/u/Lab/L1.pdf")
        let organized = try #require(store.organized(recording.id))
        #expect(organized.decks == ["/u/Lab/L1.pdf", "/u/Other.pdf"])
        #expect(organized.supplements.map(\.deck) == ["/u/Lab/L1.pdf"])
        #expect(saved.relatedDecks == ["/u/Lab/L1.pdf", "/u/Other.pdf"])
    }

    @Test("缓存：PDF 的文字缓存、PPT 的转换和文字缓存按新路径改名")
    func caches() throws {
        let box = try Sandbox()
        let converted = box.url("Converted"), text = box.url("Text")
        for folder in [converted, text] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        // PDF：文字缓存按 PDF 自己的指纹取名
        let pdf = try box.write("a/Lecture 9.pdf")
        try Data("ocr".utf8).write(to: text.appendingPathComponent(AppPaths.fingerprint(of: pdf) + ".json"))
        let oldPDF = pdf.path
        try box.move("a/Lecture 9.pdf", "b/Lecture09.pdf")
        let newPDF = box.url("b/Lecture09.pdf")
        DeckRegistry.relocateCaches(from: oldPDF, to: newPDF, kind: .pdf, converted: converted, text: text)
        #expect(FileManager.default.fileExists(atPath: text.appendingPathComponent(AppPaths.fingerprint(of: newPDF) + ".json").path))

        // PPT：先改转换出来的 PDF，再改它的文字缓存
        let slides = try box.write("a/Week8.pptx")
        let convertedPDF = converted.appendingPathComponent(AppPaths.fingerprint(of: slides) + ".pdf")
        try Data("pdf".utf8).write(to: convertedPDF)
        try Data("text".utf8).write(to: text.appendingPathComponent(AppPaths.fingerprint(of: convertedPDF) + ".json"))
        let oldSlides = slides.path
        try box.move("a/Week8.pptx", "a/Week08.pptx")
        let newSlides = box.url("a/Week08.pptx")
        DeckRegistry.relocateCaches(from: oldSlides, to: newSlides, kind: .slides, converted: converted, text: text)
        let newConverted = converted.appendingPathComponent(AppPaths.fingerprint(of: newSlides) + ".pdf")
        #expect(FileManager.default.fileExists(atPath: newConverted.path))
        #expect(FileManager.default.fileExists(atPath: text.appendingPathComponent(AppPaths.fingerprint(of: newConverted) + ".json").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: converted.path).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: text.path).count == 2)
    }
}
