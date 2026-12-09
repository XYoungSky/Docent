import AppKit
import Observation
import PDFKit

/// 录音问答（v2.3）：在「课堂录音」窗口里，就选中的这节课提问。
///
/// 和 AI 面板用同一个讲解区网页（`index.html`，`mode: "lecture"`）和同样的请求规则（`ChatRecovery`、
/// `PromptBuilder.lectureRequest`），但上下文是这节课的转写、整理结果和确认过的课件，而不是正在看的课件。
/// 只在用户提问时才把这些发给模型（硬性原则第 2 条）。对话存在录音文件夹的 `chat.json`，删录音时一起删掉。
@MainActor
@Observable
final class LectureChatController {
    private(set) var isStreaming = false
    private(set) var hasMessages = false
    var draft = ""
    /// 递增以请求输入框获得焦点。
    private(set) var focusRequest = 0
    private(set) var recordingID: String?
    private(set) var recordingTitle = ""
    /// 现在不能提问的原因（录音中、还没有转写、没有 API Key…）；能提问时为空。
    private(set) var blocked: String?

    /// 讲解区网页。面板第一次打开时才建（`prepareWeb`），不打开就不占一个网页进程。
    @ObservationIgnored private(set) var web: ChatWebBridge?
    /// 点回答里的 [mm:ss]：跳到这条录音的这个时间。
    @ObservationIgnored var onSeek: ((Double) -> Void)?
    /// 播放器停在这条录音的哪里（没有载入这条录音时为空）。随提问告诉模型。
    @ObservationIgnored var playbackTime: (() -> Double?)?
    /// 点回答里的课件页：打开课件，翻到这一页。
    @ObservationIgnored var onOpenPage: ((String, Int) -> Void)?
    /// 发请求（测试时换成假的）。
    @ObservationIgnored var transport: (ConnectionConfig, Data) -> AsyncThrowingStream<StreamEvent, Error> = { config, body in
        OpenAIClient.stream(config: config, body: body)
    }

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let stats: StatsStore
    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private var thread: ChatThread?
    @ObservationIgnored private var messages: [ChatMessage] = []
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var streamingID: UUID?
    @ObservationIgnored private var statuses: [UUID: String] = [:]
    @ObservationIgnored private var flushPending = false
    /// 确认过的课件：路径和页数（回答里的课件页链接用）。
    @ObservationIgnored private var decks: [(path: String, title: String, pageCount: Int)] = []
    /// `decks` 是按哪几份课件读的：选着这条录音时做完「AI 整理」，确认的课件变了要重读。
    @ObservationIgnored private var deckPaths: [String] = []

    /// 回答里能点的课件（名字和页数）。
    var deckLinks: [(title: String, pageCount: Int)] { decks.map { ($0.title, $0.pageCount) } }
    /// 读过的课件文字，按路径缓存；换录音时清掉。
    @ObservationIgnored private var deckText: [String: [String]] = [:]

    init(settings: AppSettings, stats: StatsStore, store: RecordingStore) {
        self.settings = settings
        self.stats = stats
        self.store = store
    }

    /// 建好讲解区网页（面板打开时调用）。
    func prepareWeb() -> ChatWebBridge {
        if let web { return web }
        let bridge = ChatWebBridge()
        bridge.onEvent = { [weak self] event in self?.handle(event) }
        web = bridge
        return bridge
    }

    func requestFocus() { focusRequest += 1 }

    /// 字号、字体、界面语言变了：网页重新显示一遍。
    func refresh() { pushAll() }

    // MARK: - 选中的录音

    /// 选中了一条录音（或者什么都没选）。同一条录音时只更新标题和能不能提问。
    /// - Parameter blocked: 不能提问的原因，由录音窗口按录音的状态和设置给出。
    func show(_ recording: Recording?, blocked: String?) {
        if recording?.id != recordingID {
            stopForSwitch()
            recordingID = recording?.id
            decks = []
            deckPaths = []
            deckText = [:]
            var loaded = recording.flatMap { store.chat($0.id) } ?? recording.map { ChatThread(sourcePath: store.folder($0.id).path) }
            if loaded?.id == nil { loaded?.id = UUID() }
            thread = loaded
            messages = loaded?.messages ?? []
            statuses = [:]
            hasMessages = !messages.isEmpty
            if let recording { loadDecks(recording.id) }
            self.blocked = blocked
            recordingTitle = recording?.title ?? ""
            pushAll()
            return
        }
        if let recording, store.organized(recording.id)?.decks ?? [] != deckPaths { loadDecks(recording.id) }
        guard blocked != self.blocked || recording?.title != recordingTitle else { return }
        self.blocked = blocked
        recordingTitle = recording?.title ?? ""
        // 录音或转写重新开始时，正在进行的回答停下（转写变了，上下文跟着变）
        if blocked != nil { interrupt() }
        pushMeta()
    }

    /// 这条录音要删掉了：停下，不再保存。
    func forget(_ id: String) {
        guard id == recordingID else { return }
        streamTask?.cancel()
        streamTask = nil
        streamingID = nil
        isStreaming = false
        thread = nil
        messages = []
        hasMessages = false
        recordingID = nil
        pushAll()
    }

    /// 录音、转写重新开始了：停下正在进行的回答。
    func interrupt() {
        guard isStreaming else { return }
        streamTask?.cancel()
    }

    /// 换录音前停下正在进行的回答：已经写出的部分标成“已停止”，存进原来那条录音（之后结束的旧请求找不到它，不会再改）。
    private func stopForSwitch() {
        guard isStreaming else { return }
        streamTask?.cancel()
        if let id = streamingID, let index = messages.firstIndex(where: { $0.id == id }) {
            if messages[index].content.isEmpty && (messages[index].reasoning ?? "").isEmpty {
                messages.remove(at: index)
            } else {
                messages[index].stopped = true
            }
        }
        streamTask = nil
        streamingID = nil
        isStreaming = false
        persist()
    }

    // MARK: - 提问

    func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, send(text) else { return }
        draft = ""
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        guard canAsk else { return false }
        var question = ChatMessage(role: .user, content: text)
        question.sentText = PromptBuilder.lectureQuestion(text, playback: playbackTime?(), english: Localizer.shared.isEnglish)
        append(question)
        startStream()
        return true
    }

    var canAsk: Bool { recordingID != nil && blocked == nil && !isStreaming && thread != nil }

    func stop() {
        streamTask?.cancel()
    }

    func clear() {
        guard let id = recordingID else { return }
        streamTask?.cancel()
        messages = []
        hasMessages = false
        thread?.messages = []
        thread?.updatedAt = Date()
        store.deleteChat(id)
        pushAll()
    }

    private func retry(_ id: UUID) {
        guard !isStreaming, blocked == nil, let index = messages.firstIndex(where: { $0.id == id }),
              messages[index].role == .assistant else { return }
        messages.remove(at: index)
        web?.call("Chat.remove", id.uuidString)
        guard index > 0, messages[index - 1].role == .user, index == messages.count else { return }
        startStream()
    }

    /// 回答达到长度上限被截断后接着写。
    private func continueAnswer(_ id: UUID) {
        guard canAsk, messages.last?.id == id, messages.last?.truncated == true else { return }
        var message = ChatMessage(role: .user, content: tr("继续", "Continue"))
        message.sentText = PromptBuilder.continuationPrompt
        append(message)
        startStream()
    }

    // MARK: - 请求

    private func startStream(attempt: ChatAttempt = ChatAttempt()) {
        guard let id = recordingID, messages.last?.role == .user else { return }
        let config = settings.connection(for: .lectureChat)
        var reply = ChatMessage(role: .assistant, content: "")
        reply.model = config.model
        streamingID = reply.id
        isStreaming = true
        append(reply)
        let replyID = reply.id

        streamTask = Task { [weak self] in
            var failure: Error?
            var prepared: ChatPreparedRequest?
            do {
                guard let self else { return }
                let context = try await self.makeContext(id, config: config, attempt: attempt, replyID: replyID)
                try Task.checkCancellation()
                let request = try self.prepare(context: context, config: config, attempt: attempt)
                prepared = request
                for try await event in self.transport(config, request.body) {
                    self.apply(event, to: replyID)
                }
            } catch {
                failure = error
            }
            self?.finish(replyID, error: failure, config: config, attempt: attempt, request: prepared)
        }
    }

    /// 这节课的材料：转写（有纠正版时用纠正后的句子）、整理结果、确认过的课件文字。
    private func makeContext(_ id: String, config: ConnectionConfig, attempt: ChatAttempt,
                             replyID: UUID) async throws -> PromptBuilder.LectureContext {
        guard let recording = store.load(id) else { throw CancellationError() }
        var lines = LectureOrganizer.timed(store.transcript(id), in: recording)
        let corrections = store.corrections(id)
        if let corrections {
            for index in lines.indices {
                if let text = corrections.text(segment: lines[index].segment, start: lines[index].start) { lines[index].text = text }
            }
        }
        let organized = store.organized(id)
        var deckList: [LectureOrganizer.Deck] = []
        for path in organized?.decks ?? [] {
            if deckText[path] == nil {
                setStatus(tr("正在读取课件文字…", "Reading the slides…"), for: replyID)
                deckText[path] = await LectureController.fullText(URL(fileURLWithPath: path)) ?? []
                try Task.checkCancellation()
            }
            let title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            if let pages = deckText[path], !pages.isEmpty { deckList.append(.init(path: path, title: title, pages: pages)) }
        }
        setStatus(nil, for: replyID)

        let tokenScale = settings.quirks(config.providerID, config.model).tokenScale ?? 1
        let budget = Int(Double(settings.contextTokenBudget(config.providerID, config.model)) * attempt.budgetScale / tokenScale)
        return PromptBuilder.LectureContext(
            title: recording.title, date: recording.startedAt, duration: recording.duration,
            course: recording.displayTags.first, transcript: lines, corrected: corrections != nil,
            notes: organized?.supplements ?? [], decks: deckList, historyLimit: settings.historyLimit,
            tokenBudget: budget, english: Localizer.shared.isEnglish)
    }

    private func prepare(context: PromptBuilder.LectureContext, config: ConnectionConfig,
                         attempt: ChatAttempt) throws -> ChatPreparedRequest {
        let built = PromptBuilder.lectureRequest(history: messages.filter { $0.id != streamingID }, context: context)
        let quirks = settings.quirks(config.providerID, config.model)
        let maxTokens = ChatRecovery.maxTokens(estimatedInput: built.estimatedTokens, hasImage: false, attempt: attempt,
                                               config: config, settings: settings)
        let options = OpenAIClient.RequestOptions(maxTokens: maxTokens, omit: Set(quirks.omit), cacheKey: cacheKey)
        let body = try OpenAIClient.makeBody(config: config, messages: built.messages, options: options)
        return ChatPreparedRequest(body: body.data, optionalParameters: body.optionalParameters, maxTokens: maxTokens,
                                   sentImage: false, estimatedTokens: built.estimatedTokens)
    }

    /// 同一条录音的请求共用的缓存路由键。
    private var cacheKey: String? {
        recordingID.map { "docent-lecture-" + AppPaths.hash($0) }
    }

    private func apply(_ event: StreamEvent, to id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        switch event {
        case .reasoning(let text): messages[index].reasoning = (messages[index].reasoning ?? "") + text
        case .content(let text): messages[index].content += text
        case .usage(let usage): messages[index].usage = usage
        case .finish(let reason): messages[index].truncated = reason == "length" ? true : nil
        case .retrying(let attempt, let total):
            statuses[id] = tr("连接中断，正在重试（\(attempt)/\(total)）…", "Connection lost, retrying (\(attempt)/\(total))…")
        }
        if case .retrying = event {} else { statuses[id] = nil }
        scheduleFlush(id)
    }

    private func finish(_ id: UUID, error: Error?, config: ConnectionConfig, attempt: ChatAttempt, request: ChatPreparedRequest?) {
        let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
        if streamingID == id {
            streamTask = nil
            streamingID = nil
            isStreaming = false
        }
        statuses[id] = nil
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }

        if cancelled {
            if messages[index].content.isEmpty && (messages[index].reasoning ?? "").isEmpty {
                // 没有任何输出就停下了：只撤回回答，提问留着，可以重新生成或者改了再问
                messages.remove(at: index)
                web?.call("Chat.remove", id.uuidString)
                persist()
                return
            }
            messages[index].stopped = true
        } else if let error {
            if messages[index].content.isEmpty,
               let next = ChatRecovery.retry(after: error, config: config, attempt: attempt, request: request, settings: settings) {
                messages.remove(at: index)
                web?.call("Chat.remove", id.uuidString)
                startStream(attempt: next)
                return
            }
            messages[index].error = error.localizedDescription
        } else {
            ChatRecovery.learn(from: messages[index], config: config, attempt: attempt, request: request, settings: settings)
            recordStats(messages[index])
        }
        push(messages[index])
        persist()
    }

    private func recordStats(_ reply: ChatMessage) {
        guard reply.error == nil, !reply.content.isEmpty, let id = recordingID else { return }
        let recording = store.load(id)
        let deck = recording?.deckPath ?? decks.first?.path ?? recording?.coursePath ?? store.folder(id).path
        stats.recordReply(deck: deck, page: nil, model: reply.model, kind: .question, task: .lectureChat,
                          usage: reply.usage, at: reply.createdAt)
    }

    private func setStatus(_ text: String?, for id: UUID) {
        guard statuses[id] != text else { return }
        statuses[id] = text
        if let message = messages.first(where: { $0.id == id }) { push(message) }
    }

    // MARK: - 课件

    /// 整理时确认过的课件和页数（回答里的「课件名 第 N 页」据此变成链接）。
    private func loadDecks(_ id: String) {
        let paths = store.organized(id)?.decks ?? []
        deckPaths = paths
        guard !paths.isEmpty else {
            decks = []
            pushMeta()
            return
        }
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                paths.compactMap { path -> (String, String, Int)? in
                    let url = URL(fileURLWithPath: path)
                    guard let pdf = LectureOrganizer.pdfURL(for: url), let count = PDFDocument(url: pdf)?.pageCount else { return nil }
                    return (path, url.deletingPathExtension().lastPathComponent, count)
                }
            }.value
            guard let self, self.recordingID == id, self.deckPaths == paths else { return }
            self.decks = found.map { (path: $0.0, title: $0.1, pageCount: $0.2) }
            self.pushMeta()
        }
    }

    // MARK: - 网页

    private func handle(_ event: WebEvent) {
        switch event {
        case .ready:
            pushAll()
        case .copy(let text):
            NSPasteboard.copy(text)
        case .retry(let id), .regenerate(let id):
            retry(id)
        case .continueAnswer(let id):
            continueAnswer(id)
        case .ask(let text):
            send(text)
        case .seek(let time):
            onSeek?(time)
        case .deckPage(let index, let page):
            if decks.indices.contains(index) { onOpenPage?(decks[index].path, page) }
        case .contextMenu(let info):
            showContextMenu(info)
        case .figure(let payload):
            FigurePreview.shared.show(payload, from: web?.webView.window, settings: settings)
        case .gotoPage, .quick:
            // 讲解课件才有的操作；录音问答的网页里没有这些入口
            break
        }
    }

    private func showContextMenu(_ info: WebContextInfo) {
        var groups: [[PopMenuItem]] = []
        if !info.selection.isEmpty {
            let text = info.selection
            groups.append([
                PopMenuItem(tr("拷贝", "Copy"), icon: "doc.on.doc", shortcut: "⌘C") { NSPasteboard.copy(text) },
                PopMenuItem(tr("引用到输入框", "Quote in reply"), icon: "text.quote") { [weak self] in self?.quote(text) },
            ])
        }
        if let time = info.time {
            groups.append([PopMenuItem(tr("从 \(LectureOrganizer.clock(time)) 播放", "Play from \(LectureOrganizer.clock(time))"),
                                       icon: "play") { [weak self] in self?.onSeek?(time) }])
        }
        if let index = info.deck, let page = info.page, decks.indices.contains(index) {
            let deck = decks[index]
            groups.append([PopMenuItem(tr("打开「\(deck.title)」第 \(page) 页", "Open “\(deck.title)” at page \(page)"),
                                       icon: "arrow.turn.down.right") { [weak self] in self?.onOpenPage?(deck.path, page) }])
        }
        if let link = info.link {
            groups.append([
                PopMenuItem(tr("打开链接", "Open Link"), icon: "safari") { NSWorkspace.shared.open(link) },
                PopMenuItem(tr("拷贝链接", "Copy Link"), icon: "link") { NSPasteboard.copy(link.absoluteString) },
            ])
        }
        if let id = info.messageID, let message = messages.first(where: { $0.id == id }), !message.content.isEmpty {
            var items = [PopMenuItem(tr("拷贝这条消息", "Copy Message"), icon: "doc.on.clipboard") { NSPasteboard.copy(message.content) }]
            if info.isAssistant, !isStreaming, blocked == nil, messages.last?.id == id {
                items.append(PopMenuItem(tr("重新生成", "Regenerate"), icon: "arrow.clockwise") { [weak self] in self?.retry(id) })
            }
            groups.append(items)
        }
        guard !groups.isEmpty, let window = web?.webView.window else { return }
        let items = groups.enumerated().flatMap { index, group in index == 0 ? group : [.separator] + group }
        PopMenu.shared.show(items, placement: .at(info.point), in: window)
    }

    private func quote(_ text: String) {
        let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        draft = quoted + "\n\n" + draft
        requestFocus()
    }

    private func append(_ message: ChatMessage) {
        messages.append(message)
        hasMessages = true
        web?.call("Chat.upsert", dto(message))
        if message.role == .user { persist() }
    }

    /// 流式输出时合并到下一帧再推给网页。
    private func scheduleFlush(_ id: UUID) {
        guard !flushPending else { return }
        flushPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard let self else { return }
            self.flushPending = false
            if let message = self.messages.first(where: { $0.id == id }) { self.push(message) }
        }
    }

    private func push(_ message: ChatMessage) {
        web?.call("Chat.upsert", dto(message))
    }

    private func pushAll() {
        web?.call("Chat.reset", ["messages": messages.map(dto), "meta": meta()])
    }

    private func pushMeta() {
        web?.call("Chat.setMeta", meta())
    }

    private func meta() -> [String: Any] {
        let recording = recordingID.flatMap { store.load($0) }
        return [
            "mode": "lecture",
            "title": recordingTitle,
            "hasDocument": recordingID != nil,
            "blocked": blocked.map { $0 as Any } ?? NSNull(),
            "duration": recording?.duration ?? 0,
            "date": recording.map { $0.startedAt.timeIntervalSince1970 * 1000 } ?? 0,
            "decks": decks.map { ["title": $0.title, "pageCount": $0.pageCount] as [String: Any] },
            "pageCount": 0,
            "fontSize": settings.chatFontSize,
            "serif": settings.chatSerif,
            "lang": Localizer.shared.code,
            "record": NSNull(),
        ]
    }

    private func dto(_ message: ChatMessage) -> [String: Any] {
        message.webPayload(streaming: message.id == streamingID, status: statuses[message.id])
    }

    private func persist() {
        guard var thread, let id = recordingID else { return }
        thread.messages = messages
        thread.updatedAt = Date()
        self.thread = thread
        store.saveChat(thread, for: id)
    }
}
