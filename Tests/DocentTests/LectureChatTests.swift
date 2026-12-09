import Foundation
import PDFKit
import Testing
@testable import Docent

/// 录音问答（v2.3）：请求组装要保证前缀缓存（系统提示逐字不变、历史只追加），材料超出预算时按固定的顺序截取；
/// 对话存在录音文件夹里，删掉录音后不会被写回来。
@Suite("录音问答")
@MainActor
struct LectureChatTests {
    private typealias Line = LectureOrganizer.TimedLine

    private func context(_ lines: [Line], budget: Int? = nil, decks: [LectureOrganizer.Deck] = [],
                         notes: [LectureOrganizer.Supplement] = [], english: Bool = false) -> PromptBuilder.LectureContext {
        PromptBuilder.LectureContext(title: "Week 4", date: Date(timeIntervalSince1970: 1_765_000_000), duration: 3_000,
                                     course: "COMP3021", transcript: lines, notes: notes, decks: decks,
                                     historyLimit: 20, tokenBudget: budget, english: english)
    }

    private func lines(count: Int, every seconds: Double = 10, text: String = "The process control block stores the registers.") -> [Line] {
        (0..<count).map { Line(time: Double($0) * seconds, text: "\(text) #\($0)") }
    }

    private func question(_ text: String, playback: Double? = nil) -> ChatMessage {
        var message = ChatMessage(role: .user, content: text)
        message.sentText = PromptBuilder.lectureQuestion(text, playback: playback, english: false)
        return message
    }

    @Test("系统提示只看录音的内容：第二轮和第一轮逐字相同，历史按发出时的文字追加")
    func stablePrefix() throws {
        let ctx = context(lines(count: 20))
        let q1 = question("这节课讲了什么？", playback: 65)
        let first = PromptBuilder.lectureRequest(history: [q1], context: ctx)
        var a1 = ChatMessage(role: .assistant, content: "讲了 PCB [00:10]。")
        a1.usage = nil
        let q2 = question("PCB 里有什么？", playback: 300)
        let second = PromptBuilder.lectureRequest(history: [q1, a1, q2], context: ctx)

        let system1 = try #require(first.messages.first?["content"] as? String)
        let system2 = try #require(second.messages.first?["content"] as? String)
        #expect(system1 == system2)
        #expect(!system1.contains("01:05") && !system1.contains("05:00"))   // 播放位置不进系统提示
        #expect(second.messages.count == 4)
        #expect(second.messages[1]["content"] as? String == q1.sentText)
        #expect((second.messages[1]["content"] as? String)?.hasPrefix("【我听到录音的 01:05】") == true)
        #expect(second.messages[2]["content"] as? String == "讲了 PCB [00:10]。")
        #expect(second.messages[3]["content"] as? String == q2.sentText)
    }

    @Test("当轮提问：播放器停在开头或没载入时不加播放位置")
    func playbackPrefix() {
        #expect(PromptBuilder.lectureQuestion("Q", playback: nil, english: false) == "Q")
        #expect(PromptBuilder.lectureQuestion("Q", playback: 0.4, english: true) == "Q")
        #expect(PromptBuilder.lectureQuestion("Q", playback: 3_725, english: true) == "[I'm at 1:02:05 in the recording]\n\nQ")
    }

    @Test("转写大约 30 秒并成一段，段首是录音时间；空句跳过")
    func paragraphs() {
        let input = [Line(time: 0, text: "a"), Line(time: 12, text: " "), Line(time: 20, text: "b"),
                     Line(time: 31, text: "c"), Line(time: 3_700, text: "d")]
        #expect(PromptBuilder.lectureParagraphs(input) == ["[00:00] a b", "[00:31] c", "[1:01:40] d"])
    }

    @Test("材料：概况、纠正提示、整理结果（带课件名和页码）、课件文字都在，中英两版说明不同")
    func material() throws {
        let deck = LectureOrganizer.Deck(path: "/c/04-processes.pdf", title: "04-processes", pages: ["PCB fields", "Context switch"])
        let notes = [LectureOrganizer.Supplement(kind: .supplement, deck: deck.path, page: 2, point: "切换要保存寄存器", quote: "", time: 65),
                     LectureOrganizer.Supplement(kind: .arrangement, deck: nil, page: nil, point: "周五交作业", quote: "", time: 2_900)]
        var ctx = context(lines(count: 3), decks: [deck], notes: notes)
        ctx.corrected = true
        let zh = PromptBuilder.lectureSystemPrompt(ctx)
        #expect(zh.contains("课程：COMP3021"))
        #expect(zh.contains("已参照课件纠正过一遍"))
        #expect(zh.contains("- [01:05] 切换要保存寄存器（04-processes 第 2 页）"))
        #expect(zh.contains("课程安排：\n- [48:20] 周五交作业"))
        #expect(zh.contains("<deck id=\"1\" title=\"04-processes\">"))
        ctx.english = true
        let en = PromptBuilder.lectureSystemPrompt(ctx)
        #expect(en.hasPrefix("You are helping a student review a recorded lecture."))
        #expect(en.contains("(04-processes, page 2)"))
        // 写作说明对所有录音逐字相同（这节课的材料在最后），换一条录音时这一段也能命中缓存
        let other = PromptBuilder.lectureSystemPrompt(context(lines(count: 1), english: true))
        let shared = zip(en, other).prefix { $0 == $1 }.count
        #expect(shared > 600)
    }

    @Test("超出预算：先缩短课件、再省略课件，最后才截短转写（保留开头，注明从哪里起省略）")
    func budget() {
        let deck = LectureOrganizer.Deck(path: "/c/a.pdf", title: "a", pages: Array(repeating: String(repeating: "slide text ", count: 100), count: 200))
        let long = lines(count: 400)

        // 预算够转写、不够完整的课件：课件每页缩短
        let roomy = PromptBuilder.lectureMaterial(context(long, budget: 40_000, decks: [deck]))
        #expect(roomy.contains("#399"))
        #expect(roomy.contains("<deck id=\"1\""))
        #expect(!roomy.contains(String(repeating: "slide text ", count: 100)))

        // 只够转写：课件省略
        let tight = PromptBuilder.lectureMaterial(context(long, budget: 16_000, decks: [deck]))
        #expect(tight.contains("#399"))
        #expect(tight.contains("课件文字因篇幅所限省略"))

        // 转写也放不下：保留开头
        let tiny = PromptBuilder.lectureMaterial(context(long, budget: 6_000))
        #expect(tiny.contains("#0"))
        #expect(!tiny.contains("#399"))
        #expect(tiny.contains("之后的转写因篇幅所限省略"))
        // 同样的输入得到同样的文字
        #expect(tiny == PromptBuilder.lectureMaterial(context(long, budget: 6_000)))
    }

    // MARK: - 保存和完整流程

    private func withStore(_ body: (RecordingStore, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LectureChat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(RecordingStore(root: root.appendingPathComponent("Recordings")), root)
    }

    @Test("对话存在录音文件夹里；录音删掉以后保存不会重新建出文件夹")
    func storage() async throws {
        try await withStore { store, _ in
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
            let r = try store.create(title: "L", coursePath: nil, deckPath: nil, locale: "en_US", bitRate: 32_000)
            var thread = ChatThread(sourcePath: store.folder(r.id).path)
            thread.messages = [ChatMessage(role: .user, content: "hi")]
            store.saveChat(thread, for: r.id)
            #expect(store.chat(r.id)?.messages.map(\.content) == ["hi"])
            try store.delete(r.id)
            store.saveChat(thread, for: r.id)
            #expect(!FileManager.default.fileExists(atPath: store.folder(r.id).path))
            #expect(store.all().isEmpty)
        }
    }

    @Test("选着录音时做完「AI 整理」：确认的课件马上变成可以点的链接，不用重新选")
    func decksAfterOrganizing() async throws {
        try await withStore { store, root in
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
            let deck = root.appendingPathComponent("04-processes.pdf")
            let pdf = PDFDocument()
            for index in 0..<3 { pdf.insert(PDFPage(), at: index) }
            #expect(pdf.write(to: deck))
            let r = try store.create(title: "Week 4", coursePath: nil, deckPath: nil, locale: "en_US", bitRate: 32_000)

            let name = "DocentTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            let chat = LectureChatController(settings: AppSettings(defaults: defaults),
                                             stats: StatsStore(fileURL: root.appendingPathComponent("Stats.json")), store: store)
            chat.show(store.load(r.id), blocked: nil)
            #expect(chat.deckLinks.isEmpty)

            try store.saveOrganized(.init(decks: [deck.path], supplements: [], createdAt: Date()), for: r.id)
            chat.show(store.load(r.id), blocked: nil)
            for _ in 0..<200 where chat.deckLinks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(chat.deckLinks.map(\.title) == ["04-processes"])
            #expect(chat.deckLinks.first?.pageCount == 3)
        }
    }

    @Test("用假的请求跑两轮：同一个系统提示，第二轮带上第一轮；保存进 chat.json；换录音后停下的回答存回原来那条")
    func controllerRun() async throws {
        try await withStore { store, root in
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
            var r = try store.create(title: "Week 4", coursePath: nil, deckPath: nil, locale: "en_US", bitRate: 32_000)
            r.segments = [.init(index: 1, startedAt: Date(), duration: 600, state: .complete, transcribed: true)]
            try store.save(r)
            try store.appendTranscript([TranscriptLine(segment: 1, start: 5, end: 8, text: "The PCB stores the registers.")], to: r.id)
            let other = try store.create(title: "Week 5", coursePath: nil, deckPath: nil, locale: "en_US", bitRate: 32_000,
                                         now: Date().addingTimeInterval(60))

            let name = "DocentTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            let chat = LectureChatController(settings: AppSettings(defaults: defaults),
                                             stats: StatsStore(fileURL: root.appendingPathComponent("Stats.json")), store: store)
            var bodies: [[[String: Any]]] = []
            var hang = false
            chat.transport = { _, body in
                let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                bodies.append(json?["messages"] as? [[String: Any]] ?? [])
                let waits = hang
                return AsyncThrowingStream { continuation in
                    continuation.yield(.content("Answer \(bodies.count) [00:05]"))
                    if waits { return }   // 不结束：模拟还在输出
                    continuation.yield(.finish("stop"))
                    continuation.finish()
                }
            }

            chat.show(store.load(r.id), blocked: nil)
            #expect(chat.canAsk)
            chat.send("What is a PCB?")
            while chat.isStreaming { await Task.yield() }
            chat.send("And registers?")
            while chat.isStreaming { await Task.yield() }

            #expect(bodies.count == 2)
            let system1 = bodies[0].first?["content"] as? String
            #expect(system1 != nil && system1 == bodies[1].first?["content"] as? String)
            #expect(system1?.contains("[00:05] The PCB stores the registers.") == true)
            #expect(bodies[1].count == 4)
            #expect(bodies[1][2]["content"] as? String == "Answer 1 [00:05]")
            #expect(store.chat(r.id)?.messages.map(\.content) == ["What is a PCB?", "Answer 1 [00:05]", "And registers?", "Answer 2 [00:05]"])

            // 输出到一半换到另一条录音：写出的部分标成已停止，存回原来那条
            hang = true
            chat.send("One more?")
            while bodies.count < 3 { await Task.yield() }
            for _ in 0..<20 { await Task.yield() }
            chat.show(store.load(other.id), blocked: nil)
            #expect(!chat.isStreaming && !chat.hasMessages)
            let saved = try #require(store.chat(r.id))
            #expect(saved.messages.count == 6)
            #expect(saved.messages.last?.stopped == true)
            #expect(saved.messages.last?.content.hasPrefix("Answer 3") == true)

            // 不能提问时不发请求
            chat.show(store.load(other.id), blocked: "no transcript")
            #expect(!chat.send("Q"))
            #expect(bodies.count == 3)
        }
    }
}
