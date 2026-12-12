import Foundation

// 本机 Codex CLI 当服务商（v2.4，plan.md #6）：进程和 JSON-RPC。
//
// 走 `codex app-server`：stdio 上的 JSON-RPC，每行一个 JSON。不用登录、不填 Key，请求用用户自己在
// Codex CLI 里登录的 ChatGPT 账号；Docent 不读、不复制 `~/.codex/auth.json`。
//
// Codex 本来是能跑命令、改文件的 agent，这里只让它回答问题：启动时关掉所有工具（`CodexLockdown`），
// 线程用只读沙盒、从不审批、不保存会话（ephemeral），工作目录是缓存里的空文件夹（不是课程文件夹）；
// 万一还是出现工具调用或审批请求（包括分派子代理），立即停下并报错，并结束整个进程（`CodexHost.discard`）。
//
// 只用不需要声明 `experimentalApi` 的接口：initialize、experimentalFeature/list、config/read、model/list、
// account/rateLimits/read、thread/start、thread/inject_items、thread/unsubscribe、turn/start、turn/interrupt。

/// 一个 `codex app-server` 子进程，以及它上面的 JSON-RPC。
final class CodexConnection: @unchecked Sendable {
    typealias Handler = @Sendable (CodexSignal) -> Void

    let executable: String
    /// `initialize` 读到的版本号，测试连接时显示。启动完成前写一次，之后只读。
    var version: CodexVersion?
    private let process = Process()
    private let input: FileHandle
    /// 下面的可变状态都在锁里读写：stdout、stderr 的回调和进程退出的回调在各自的后台队列上。
    private let lock = NSLock()
    private var nextID = 0
    private var pending: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    /// 按线程分发通知。
    private var handlers: [String: Handler] = [:]
    private var buffer = Data()
    private var errorTail = Data()
    private var exited = false

    init(executable: String, arguments: [String], directory: URL) throws {
        self.executable = executable
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        input = stdin.fileHandleForWriting
        // 子进程退出后再往管道里写会触发 SIGPIPE，默认会让整个应用退出；改成让写入返回错误
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"] + arguments
        process.currentDirectoryURL = directory
        process.environment = Self.environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.receive(data) }
        }
        // stderr 只留最后一段，启动失败时显示；不读的话管道满了子进程会卡住
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.keepError(data) }
        }
        process.terminationHandler = { [weak self] _ in self?.terminated() }
        do {
            try process.run()
        } catch {
            throw CodexError.launch(error.localizedDescription)
        }
    }

    /// 和 GUI 应用一样只给系统目录（实测这样就能运行）；主目录、临时目录、语言照传，`CODEX_HOME` 设过就沿用。
    private static var environment: [String: String] {
        let current = ProcessInfo.processInfo.environment
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        for key in ["TMPDIR", "LANG", "USER", "LOGNAME", "CODEX_HOME"] {
            if let value = current[key] { environment[key] = value }
        }
        return environment
    }

    var isRunning: Bool {
        lock.withLock { !exited } && process.isRunning
    }

    /// 关掉 stdin 时 app-server 会自己退出（实测）；应用退出时管道关闭，它也跟着退出。
    func terminate() {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    // MARK: 请求

    /// 发一个请求，等它的结果。`timeout` 为空时一直等（`turn/start` 只是开始一轮，很快返回）。
    func request(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval? = 60) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { continuation in
            let id: Int? = lock.withLock {
                guard !exited else { return nil }
                nextID += 1
                pending[nextID] = { continuation.resume(with: $0) }
                return nextID
            }
            guard let id else {
                continuation.resume(throwing: CodexError.launch(errorDetail))
                return
            }
            if !send(["id": id, "method": method, "params": params]) {
                complete(id, .failure(CodexError.launch(errorDetail)))
                return
            }
            if let timeout {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.complete(id, .failure(CodexError.timeout))
                }
            }
        }
    }

    /// 不等结果的请求（停止一轮、退订线程）：失败了也无所谓。
    func fire(_ method: String, _ params: [String: Any]) {
        let id: Int = lock.withLock {
            nextID += 1
            return nextID
        }
        _ = send(["id": id, "method": method, "params": params])
    }

    func notify(_ method: String) {
        _ = send(["method": method])
    }

    /// 握手。返回 userAgent 里的版本号（读不出时为空）。
    func initialize() async throws -> CodexVersion? {
        let result = try await request("initialize", [
            "clientInfo": ["name": "docent", "title": AppInfo.name, "version": AppInfo.version],
        ], timeout: 20)
        notify("initialized")
        return (result["userAgent"] as? String).flatMap(CodexVersion.init(userAgent:))
    }

    func subscribe(_ threadID: String, _ handler: @escaping Handler) {
        lock.withLock { handlers[threadID] = handler }
    }

    func unsubscribe(_ threadID: String) {
        _ = lock.withLock { handlers.removeValue(forKey: threadID) }
    }

    // MARK: 收发

    private func send(_ message: [String: Any]) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return false }
        data.append(0x0A)
        return lock.withLock {
            guard !exited else { return false }
            do {
                try input.write(contentsOf: data)
                return true
            } catch {
                return false
            }
        }
    }

    private func complete(_ id: Int, _ result: Result<[String: Any], Error>) {
        let callback = lock.withLock { pending.removeValue(forKey: id) }
        callback?(result)
    }

    private func receive(_ data: Data) {
        let lines: [Data] = lock.withLock {
            buffer.append(data)
            var lines: [Data] = []
            while let newline = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            return lines
        }
        for line in lines {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            dispatch(message)
        }
    }

    private func dispatch(_ message: [String: Any]) {
        guard let method = message["method"] as? String else {
            // 请求的结果
            guard let id = message["id"] as? Int else { return }
            if let error = message["error"] as? [String: Any] {
                complete(id, .failure(CodexError.server(error["message"] as? String ?? "unknown")))
            } else {
                complete(id, .success(message["result"] as? [String: Any] ?? [:]))
            }
            return
        }
        let params = message["params"] as? [String: Any] ?? [:]
        let handler = (params["threadId"] as? String).flatMap { id in lock.withLock { handlers[id] } }
        if let id = message["id"] {
            // 服务端发来的请求（审批、向用户提问……）：一律拒绝，这一轮也停下。工具都关了，正常不会出现
            _ = send(["id": id, "error": ["code": -32000, "message": "Declined: tools are disabled in Docent"]])
            handler?(.toolUse(method))
        } else {
            handler?(CodexEvents.signal(method: method, params: params))
        }
    }

    private func keepError(_ data: Data) {
        lock.withLock {
            errorTail.append(data)
            if errorTail.count > 8_000 { errorTail.removeFirst(errorTail.count - 8_000) }
        }
    }

    /// stderr 最后几行非空的内容，去掉终端颜色代码。
    private var errorDetail: String {
        let text = String(decoding: lock.withLock { errorTail }, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: "\n")
    }

    private func terminated() {
        // stderr 的最后一段可能还在路上，稍等一下再报错，提示才完整（如 Unknown feature flag）
        Thread.sleep(forTimeInterval: 0.1)
        let (callbacks, subscribers) = lock.withLock {
            exited = true
            defer {
                pending = [:]
                handlers = [:]
            }
            return (Array(pending.values), Array(handlers.values))
        }
        let error = CodexError.launch(errorDetail)
        callbacks.forEach { $0(.failure(error)) }
        subscribers.forEach { $0(.failed(error)) }
    }
}

/// 整个应用共用一个 app-server 进程：第一次用时启动，崩了下次请求时重启，应用退出时随管道关闭一起退出。
actor CodexHost {
    static let shared = CodexHost()

    /// 回答过程中顺便得知、要记进设置的事（后台刷新的模型列表、模型的上下文窗口）。只有 `AppModel` 一处在读。
    nonisolated let discoveries: AsyncStream<CodexDiscovery>
    private nonisolated let discovered: AsyncStream<CodexDiscovery>.Continuation

    private var connection: CodexConnection?
    private var launching: (path: String, task: Task<Launched, Error>)?
    private var book = CodexThreadBook()
    /// 已经取过模型列表的进程：每个进程只在后台刷新一次。用弱引用比较对象本身，进程换掉后不会误认。
    private weak var refreshed: CodexConnection?
    /// 已经报告过的上下文窗口（服务商、模型 → token），同样的值不重复报告。
    private var reportedWindows: [String: Int] = [:]

    init() {
        (discoveries, discovered) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    private struct Launched: @unchecked Sendable {
        let connection: CodexConnection
        let version: CodexVersion?
    }

    /// 工作目录：缓存里的空文件夹。线程是只读沙盒，Codex 不会往里写；不用课程文件夹（硬性原则 1）。
    private static var directory: URL {
        AppPaths.ensure(AppPaths.caches.appendingPathComponent("Codex", isDirectory: true))
    }

    // MARK: 回答

    /// 和 `OpenAIClient.stream` 一样的接口。`body` 是 `OpenAIClient.makeBody` 组装的请求体，这里只取其中的消息；
    /// 模型和思考强度从 `config` 取，max_tokens 等 HTTP 参数 Codex 不认，忽略。
    nonisolated func stream(config: ConnectionConfig, body: Data) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.respond(config: config, body: body) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func respond(config: ConnectionConfig, body: Data, emit: @escaping @Sendable (StreamEvent) -> Void) async throws {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]] else { throw CodexError.server("invalid request") }
        let request = CodexRequest(messages: messages)
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        // “默认”不指定，用 Codex 的默认强度（用户 Codex 配置里的值）
        let effort = config.reasoningEffort == .auto ? nil : config.reasoningEffort.rawValue
        let connection = try await connect(manualPath: config.baseURL)
        refreshModelsInBackground(connection, providerID: config.providerID)

        if let previous = book.checkout(request, model: model, effort: effort) {
            var emitted = false
            do {
                try await turn(connection, request: request, model: model, effort: effort, providerID: config.providerID,
                               thread: previous) { event in
                    emitted = true
                    emit(event)
                }
                return
            } catch let error where !emitted && Self.worthFreshThread(error) {
                // 接着用的线程出了问题（例如 Codex 已经把空闲的线程卸掉了），还没有输出时换个新线程重来一次
            }
        }
        try await turn(connection, request: request, model: model, effort: effort, providerID: config.providerID,
                       thread: nil, emit: emit)
    }

    /// 换新线程重试有没有意义：停止、工具调用、登录和额度问题换线程也一样。
    private static func worthFreshThread(_ error: Error) -> Bool {
        switch error {
        case is CancellationError, CodexError.toolUse, CodexError.unauthorized, CodexError.usageLimit, CodexError.launch: false
        default: true
        }
    }

    /// 在一个线程上问一轮。`thread` 为空时开新线程（历史用 `inject_items` 塞进去）。
    private func turn(_ connection: CodexConnection, request: CodexRequest, model: String, effort: String?, providerID: UUID,
                      thread previous: CodexThreadBook.Entry?, emit: (StreamEvent) -> Void) async throws {
        let threadID: String
        let defaultEffort: String?
        /// 新线程开始时的强度不认识（用户配置里是 ultra 这类 agent 模式）时，第一轮要显式发的强度
        var override: String?
        if let previous {
            threadID = previous.threadID
            defaultEffort = previous.defaultEffort
        } else {
            let reported: String?
            (threadID, reported) = try await startThread(connection, request: request, model: model)
            (defaultEffort, override) = CodexEffort.threadDefault(reported: reported)
        }
        // turn/start 的 effort 对之后的每一轮都生效：接着问而这一轮要“默认”时，显式改回线程开始时的强度
        let sent = effort ?? previous.flatMap(CodexThreadBook.revert) ?? override
        let (signals, sink) = AsyncStream<CodexSignal>.makeStream()
        connection.subscribe(threadID) { sink.yield($0) }
        defer { connection.unsubscribe(threadID) }

        var turnID: String?
        var reply = ""
        do {
            var params: [String: Any] = ["threadId": threadID, "input": request.input]
            if let sent { params["effort"] = sent }
            let started = try await connection.request("turn/start", params)
            turnID = (started["turn"] as? [String: Any])?["id"] as? String
            reading: for await signal in signals {
                switch signal {
                case .event(let event):
                    if case .content(let text) = event { reply += text }
                    emit(event)
                case .usage(let usage, let window):
                    emit(.usage(usage))
                    if let window { report(window: window, providerID: providerID, model: model) }
                case .completed:
                    emit(.finish("stop"))
                    break reading
                case .interrupted: throw CancellationError()
                case .failed(let error): throw error
                case .toolUse(let kind): throw CodexError.toolUse(kind)
                case .ignored: continue
                }
            }
            // 停止生成时任务被取消，信号流随之结束
            try Task.checkCancellation()
        } catch {
            // 停止、出错、出现工具调用：让 Codex 停下这一轮；线程不再复用，两边的历史可能已经对不上
            if let turnID { connection.fire("turn/interrupt", ["threadId": threadID, "turnId": turnID]) }
            connection.fire("thread/unsubscribe", ["threadId": threadID])
            if case CodexError.toolUse = error { discard(connection) }
            throw error
        }
        guard !reply.isEmpty else {
            connection.fire("thread/unsubscribe", ["threadId": threadID])
            return
        }
        let entry = CodexThreadBook.Entry(threadID: threadID, instructions: request.instructions, model: model,
                                          transcript: [], images: previous?.images ?? 0,
                                          defaultEffort: defaultEffort, effort: sent ?? previous?.effort ?? defaultEffort)
        for evicted in book.checkin(entry, request: request, reply: reply) {
            connection.fire("thread/unsubscribe", ["threadId": evicted])
        }
    }

    /// 出现工具调用（包括分派子代理）时结束整个 app-server，下次提问时重新启动，线程账本随之清空。
    ///
    /// 子代理是同一个进程里的另一个线程：停下父线程这一轮并不会停下它，实测它会在后台接着跑完，继续消耗额度；
    /// Docent 也收不到它的通知（`dispatch` 只转发订阅了的线程）。分派子代理的条目在子代理第一次调用模型前几秒就到了，
    /// 这时结束进程，子代理什么都来不及做（plan.md #23）。代价是同时在答的其他请求也会失败，这种情况本来就不该出现。
    private func discard(_ connection: CodexConnection) {
        connection.terminate()
        if self.connection === connection {
            self.connection = nil
            book = CodexThreadBook()
        }
    }

    /// 开一个锁定的线程，返回线程 ID 和 Codex 报告的开始时的思考强度（用户 Codex 配置里的值，还没经过 `CodexEffort`）。
    private func startThread(_ connection: CodexConnection, request: CodexRequest, model: String) async throws -> (String, String?) {
        // 每次开线程前重新读用户配置的 MCP 服务器并逐个关掉，不依赖启动时记下的名单：
        // 启动期间同时到来的请求也一样锁定，用户中途改了 Codex 配置也跟得上
        let config = try await connection.request("config/read", [:], timeout: 20)
        let servers = ((config["config"] as? [String: Any])?["mcp_servers"] as? [String: Any]).map { Array($0.keys) } ?? []
        var params: [String: Any] = [
            "baseInstructions": request.instructions,
            "developerInstructions": CodexLockdown.developerInstructions,
            "ephemeral": true,
            "sandbox": "read-only",
            "approvalPolicy": "never",
            "cwd": Self.directory.path,
            "config": CodexLockdown.threadConfig(mcpServers: servers),
        ]
        // 没选模型时用 Codex 自己的默认模型（用户的 config.toml）
        if !model.isEmpty { params["model"] = model }
        let result = try await connection.request("thread/start", params)
        guard let threadID = (result["thread"] as? [String: Any])?["id"] as? String else {
            throw CodexError.server("thread/start returned no thread")
        }
        if !request.history.isEmpty {
            _ = try await connection.request("thread/inject_items", ["threadId": threadID, "items": request.historyItems])
        }
        return (threadID, result["reasoningEffort"] as? String)
    }

    // MARK: 测试连接

    /// 找到并启动 CLI，取模型列表，再查一次订阅额度。额度要去服务器取，登录失效时多半会在这里报错；
    /// 模型列表 Codex 有本地缓存，登录失效也可能照常返回。
    func listModels(config: ConnectionConfig) async throws -> ModelListing {
        let connection = try await connect(manualPath: config.baseURL)
        // 测试连接会更新设置里的列表，这个进程不用再在后台刷新
        refreshed = connection
        var listing = try await Self.models(connection)
        var notes = [listing.detail].compactMap { $0 }
        do {
            let limits = try await connection.request("account/rateLimits/read", [:], timeout: 20)
            if let allowance = CodexEvents.allowance(in: limits) { notes.append(allowance) }
        } catch CodexError.server(let message) where CodexEvents.isAuthFailure(message) {
            throw CodexError.unauthorized(message)
        } catch CodexError.server(let message) {
            // 用 API Key 登录的 Codex 没有订阅额度可查；别的原因也照实显示，不当作登录没问题
            notes.append(tr("没能查到订阅额度：", "Couldn't read the plan allowance: ") + message)
        }
        listing.detail = notes.isEmpty ? nil : notes.joined(separator: tr("，", ", "))
        return listing
    }

    // MARK: 顺便得知的事

    private static func models(_ connection: CodexConnection) async throws -> ModelListing {
        var models: [[String: Any]] = []
        var cursor: String?
        repeat {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let result = try await connection.request("model/list", params)
            models += result["data"] as? [[String: Any]] ?? []
            cursor = result["nextCursor"] as? String
        } while cursor != nil
        return CodexEvents.listing(models, version: connection.version)
    }

    /// 每个进程在第一次提问时在后台取一次模型列表，Codex 出了新模型也能在菜单里看到，不用去点「测试」。
    /// 不挡着这次提问（新进程第一次取要一秒多），失败了也不管，下次启动进程再取。
    private func refreshModelsInBackground(_ connection: CodexConnection, providerID: UUID) {
        guard refreshed !== connection else { return }
        refreshed = connection
        let sink = discovered
        Task.detached {
            guard let listing = try? await Self.models(connection), !listing.names.isEmpty else { return }
            sink.yield(.models(providerID: providerID, listing))
        }
    }

    private func report(window: Int, providerID: UUID, model: String) {
        guard !model.isEmpty else { return }
        let key = "\(providerID.uuidString)|\(model)"
        guard reportedWindows[key] != window else { return }
        reportedWindows[key] = window
        discovered.yield(.contextWindow(providerID: providerID, model: model, tokens: window))
    }

    // MARK: 进程

    /// 用着的进程；没有、退出了或者设置里换了路径时重新启动。
    private func connect(manualPath: String) async throws -> CodexConnection {
        let path: String
        do {
            path = try CodexLocator().locate(manual: manualPath)
        } catch {
            throw CodexError(error)
        }
        if let connection, connection.isRunning, connection.executable == path { return connection }
        if let launching, launching.path == path { return try await launching.task.value.connection }

        connection?.terminate()
        connection = nil
        book = CodexThreadBook()
        let task = Task { try await Self.launch(path: path) }
        launching = (path, task)
        do {
            let launched = try await task.value
            if launching?.path == path {
                launching = nil
                connection = launched.connection
            }
            return launched.connection
        } catch {
            if launching?.path == path { launching = nil }
            throw error
        }
    }

    /// 启动两次：第一次不带参数，查出这个版本有哪些功能（`--disable` 不存在的名字会让 codex 直接退出），
    /// 第二次带着锁定参数正式启动。MCP 服务器在每次开线程时关（`startThread`）。
    private static func launch(path: String) async throws -> Launched {
        let directory = directory
        let probe = try CodexConnection(executable: path, arguments: [], directory: directory)
        let version: CodexVersion?
        var features = Set<String>()
        do {
            version = try await probe.initialize()
            if let version, version < .minimum { throw CodexError.tooOld(version.description) }
            var cursor: String?
            repeat {
                var params: [String: Any] = ["limit": 1000]
                if let cursor { params["cursor"] = cursor }
                let result = try await probe.request("experimentalFeature/list", params, timeout: 20)
                for feature in result["data"] as? [[String: Any]] ?? [] {
                    if let name = feature["name"] as? String { features.insert(name) }
                }
                cursor = result["nextCursor"] as? String
            } while cursor != nil
            probe.terminate()
        } catch {
            probe.terminate()
            throw error
        }

        let connection = try CodexConnection(executable: path, arguments: CodexLockdown.arguments(available: features),
                                             directory: directory)
        do {
            connection.version = try await connection.initialize()
            return Launched(connection: connection, version: connection.version)
        } catch {
            connection.terminate()
            throw error
        }
    }
}
