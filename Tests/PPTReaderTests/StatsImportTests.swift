import Foundation
import Testing
@testable import PPTReader

/// 从老版本升级时，从对话记录里补录学习统计（`StatsStore.importChats`）。
@Suite("统计：从对话记录补录")
struct StatsImportTests {
    private func writeThread(_ thread: ChatThread, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(thread).write(to: directory.appendingPathComponent(UUID().uuidString + ".json"))
    }

    @Test("讲解和提问分别计次、记下页码和用量；出错的、太新的、前面不是提问的回答不算；不归到任何任务")
    func importChats() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StatsImport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let day = Date(timeIntervalSince1970: 1_750_000_000)
        let cutoff = day.addingTimeInterval(3_600)
        func user(page: Int, explains: Bool = false) -> ChatMessage {
            var message = ChatMessage(role: .user, content: "q", page: page)
            if explains { message.explainsPage = page }
            message.createdAt = day
            return message
        }
        func reply(_ prompt: Int, model: String = "m", error: String? = nil, at date: Date? = nil) -> ChatMessage {
            var message = ChatMessage(role: .assistant, content: "a")
            message.usage = TokenUsage(prompt: prompt, completion: 10, cacheHit: 5)
            message.model = model
            message.error = error
            message.createdAt = date ?? day
            return message
        }
        let messages = [
            user(page: 3, explains: true), reply(100),
            user(page: 5), reply(200, error: "boom"),          // 出错的回答不算
            user(page: 7), reply(300, at: cutoff.addingTimeInterval(1)), // 截止时间之后的由实时记录负责
            reply(400),                                         // 前面不是提问
            user(page: 2), reply(500, model: "n"),
        ]
        try writeThread(ChatThread(sourcePath: "/c/a.pdf", messages: messages), to: directory)
        try Data("坏文件".utf8).write(to: directory.appendingPathComponent("broken.json"))

        let log = StatsStore.importChats(from: directory, before: cutoff)
        let stats = try #require(log.days[StatsLog.key(for: day)])
        let deck = try #require(stats.decks["/c/a.pdf"])
        #expect(deck.explains == 1)
        #expect(deck.questions == 1)
        #expect(deck.pages == [2, 3])
        #expect(deck.tokens.requests == 2)
        #expect(deck.tokens.prompt == 600)
        #expect(deck.tokens.cacheHit == 10)
        #expect(stats.models["m"]?.prompt == 100)
        #expect(stats.models["n"]?.prompt == 500)
        #expect(stats.tasks.isEmpty)
        #expect(log.days.count == 1)
    }
}
