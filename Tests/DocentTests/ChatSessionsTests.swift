import Foundation
import Testing
@testable import Docent

/// 新会话和会话历史（v2.3）：当前会话存在原来的位置，旧会话存进 `History/<哈希>/<id>.json`。
@Suite("会话历史")
struct ChatSessionsTests {
    private final class Sandbox {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ChatSessions-\(UUID().uuidString)", isDirectory: true)
                .resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private func thread(_ path: String, _ questions: [String], page: Int? = nil, updated: Date = Date()) -> ChatThread {
        var messages: [ChatMessage] = []
        for (index, question) in questions.enumerated() {
            var message = ChatMessage(role: .user, content: question)
            message.page = page.map { $0 + index }
            messages.append(message)
            messages.append(ChatMessage(role: .assistant, content: "answer"))
        }
        var thread = ChatThread(sourcePath: path, messages: messages, lastPage: 2)
        thread.updatedAt = updated
        return thread
    }

    @Test("会话名：用户起的名字，否则第一个提问的第一行（跳过引用），没有提问时是“新会话”")
    func displayTitle() {
        var named = thread("/c/a.pdf", ["> 引用的一段\n这一页讲了什么？\n第二行"])
        #expect(named.displayTitle == "这一页讲了什么？")
        named.title = "傅里叶"
        #expect(named.displayTitle == "傅里叶")
        named.title = "  "
        #expect(named.displayTitle == "这一页讲了什么？")
        #expect(ChatThread(sourcePath: "/c/a.pdf").displayTitle == tr("新会话", "New Chat"))
    }

    @Test("旧版本写的对话（没有 id、title）照样读得出")
    func readsOldFormat() throws {
        let box = try Sandbox()
        let store = ChatStore(directory: box.root)
        let json = """
        {"sourcePath":"/c/a.pdf","messages":[{"id":"\(UUID().uuidString)","role":"user","content":"hi","isAuto":false,"stopped":false,"createdAt":"2026-11-01T10:00:00Z"}],"lastPage":4,"updatedAt":"2026-11-01T10:00:00Z"}
        """
        try Data(json.utf8).write(to: box.root.appendingPathComponent(AppPaths.hash("/c/a.pdf") + ".json"))
        let loaded = store.load(for: URL(fileURLWithPath: "/c/a.pdf"))
        #expect(loaded.messages.count == 1)
        #expect(loaded.lastPage == 4)
        #expect(loaded.id == nil && loaded.title == nil)
    }

    @Test("存进历史、列出（最近的在前）、取回、改名、删除")
    func archiveRoundTrip() throws {
        let box = try Sandbox()
        let store = ChatStore(directory: box.root)
        let source = URL(fileURLWithPath: "/c/a.pdf")
        var older = thread("/c/a.pdf", ["第一次"], page: 1, updated: Date(timeIntervalSince1970: 1_000))
        older.id = UUID()
        let newer = thread("/c/a.pdf", ["第二次", "追问"], page: 5, updated: Date(timeIntervalSince1970: 2_000))
        store.archive(older)
        store.archive(newer)   // 没有 id 的存进去时补上

        let list = store.history(for: source)
        #expect(list.map(\.title) == ["第二次", "第一次"])
        #expect(list.map(\.messageCount) == [4, 2])
        #expect(list[0].touchedPages == [5, 6])
        #expect(store.hasThread(for: source))

        let back = try #require(store.loadArchived(older.id!, for: source))
        #expect(back.messages.map(\.content) == older.messages.map(\.content))

        store.renameArchived(older.id!, for: source, to: "改过的名字")
        #expect(store.history(for: source).map(\.title).contains("改过的名字"))

        store.deleteArchived(older.id!, for: source)
        store.deleteArchived(list[0].id, for: source)
        #expect(store.history(for: source).isEmpty)
        #expect(!store.hasThread(for: source))
    }

    @Test("课件改名后，当前会话和旧会话都挪到新路径下；登记课件时旧会话的课件也算")
    func relocateMovesHistory() throws {
        let box = try Sandbox()
        let store = ChatStore(directory: box.root)
        store.save(thread("/c/Lecture 9.pdf", ["当前"]))
        var archived = thread("/c/Lecture 9.pdf", ["旧的"])
        archived.id = UUID()
        store.archive(archived)
        store.archive(thread("/c/other.pdf", ["别的课件"]))
        _ = store.history(for: URL(fileURLWithPath: "/c/other.pdf"))   // 等写入队列写完
        #expect(Set(ChatStore.sourcePaths(in: box.root)) == ["/c/Lecture 9.pdf", "/c/other.pdf"])

        var remap = PathRemap()
        remap.add(file: "/c/Lecture 9.pdf", to: "/c/Lecture09.pdf")
        remap.exists = { _ in false }
        #expect(store.relocate(using: remap) == 1)

        let new = URL(fileURLWithPath: "/c/Lecture09.pdf")
        #expect(store.load(for: new).messages.first?.content == "当前")
        let moved = store.history(for: new)
        #expect(moved.map(\.title) == ["旧的"])
        #expect(try #require(store.loadArchived(archived.id!, for: new)).sourcePath == "/c/Lecture09.pdf")
        #expect(!store.hasThread(for: URL(fileURLWithPath: "/c/Lecture 9.pdf")))
        #expect(store.history(for: URL(fileURLWithPath: "/c/other.pdf")).count == 1)
    }

    @Test("只有旧会话、没有当前会话时也算有对话（打开课件时不按内容指纹去找改名前的记录）")
    func historyOnlyCountsAsThread() throws {
        let box = try Sandbox()
        let store = ChatStore(directory: box.root)
        store.archive(thread("/c/a.pdf", ["q"]))
        _ = store.history(for: URL(fileURLWithPath: "/c/a.pdf"))   // 等写入队列写完
        #expect(store.hasThread(for: URL(fileURLWithPath: "/c/a.pdf")))
    }
}
