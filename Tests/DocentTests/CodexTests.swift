import Foundation
import Testing
@testable import Docent

/// 本机 Codex CLI 当服务商（v2.4）：不碰进程的部分。真实请求靠手动验收（plan.md #6、#23 的验收标准）。
@Suite("Codex CLI")
struct CodexTests {
    // MARK: - 找 CLI

    /// 假的文件系统：`files` 是可执行文件及其开头内容，`links` 是符号链接。
    private func locator(files: [String: String], links: [String: String] = [:], nvm: [String] = []) -> CodexLocator {
        var locator = CodexLocator()
        locator.home = "/Users/me"
        locator.isExecutable = { files[$0] != nil || links[$0] != nil }
        locator.resolve = { links[$0] ?? $0 }
        locator.head = { files[$0].map { Data($0.utf8) } }
        locator.list = { $0 == "/Users/me/.nvm/versions/node" ? nvm : [] }
        return locator
    }

    private let machO = "\u{CF}\u{FA}"
    private let npmScript = "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"
    private let npmBinary = "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"

    @Test("npm 装的 node 脚本换成包里自带的原生程序")
    func npmShim() throws {
        let locator = locator(files: [npmScript: "#!/usr/bin/env node", npmBinary: machO],
                              links: ["/opt/homebrew/bin/codex": npmScript])
        #expect(try locator.locate(manual: "") == npmBinary)
    }

    @Test("Homebrew cask 装的原生程序原样使用")
    func nativeBinary() throws {
        let locator = locator(files: ["/usr/local/bin/codex": machO])
        #expect(try locator.locate(manual: "  ") == "/usr/local/bin/codex")
    }

    @Test("手动填的路径优先，展开 ~；不能执行时报错，不再自动找")
    func manualPath() throws {
        let locator = locator(files: ["/Users/me/tools/codex": machO, "/opt/homebrew/bin/codex": machO])
        #expect(try locator.locate(manual: "~/tools/codex") == "/Users/me/tools/codex")
        #expect(throws: CodexLocator.Failure.notExecutable("/Users/me/missing")) { try locator.locate(manual: "~/missing") }
    }

    @Test("只有 node 脚本、没有自带程序时说清楚；哪里都没有时报没找到")
    func failures() {
        let script = locator(files: [npmScript: "#!/usr/bin/env node"], links: ["/opt/homebrew/bin/codex": npmScript])
        #expect(throws: CodexLocator.Failure.scriptOnly("/opt/homebrew/bin/codex")) { try script.locate(manual: "") }
        #expect(throws: CodexLocator.Failure.notFound) { try locator(files: [:]).locate(manual: "") }
    }

    @Test("nvm 的各个 node 版本也找，新版本在前")
    func nvm() throws {
        let newer = "/Users/me/.nvm/versions/node/v22.1.0/bin/codex"
        let locator = locator(files: ["/Users/me/.nvm/versions/node/v20.0.0/bin/codex": machO, newer: machO],
                              nvm: ["v20.0.0", "v22.1.0"])
        #expect(try locator.locate(manual: "") == newer)
    }

    // MARK: - 版本

    @Test("从 userAgent 读版本号并比较")
    func version() throws {
        let version = try #require(CodexVersion(userAgent: "docent/0.172.0 (Mac OS 27.2.1; arm64) unknown (docent; 2.4)"))
        #expect(version == CodexVersion(major: 0, minor: 172, patch: 0))
        #expect(version >= CodexVersion.minimum)
        #expect(CodexVersion(userAgent: "docent/0.99.3 (x)")! < CodexVersion.minimum)
        #expect(CodexVersion(major: 1, minor: 0, patch: 0) > CodexVersion.minimum)
        #expect(CodexVersion(userAgent: "no version here") == nil)
    }

    // MARK: - 锁定

    @Test("只关这个版本有的功能（不存在的名字会让 codex 退出），并关掉通知和网页搜索")
    func lockdownArguments() {
        let arguments = CodexLockdown.arguments(available: ["shell_tool", "hooks", "fast_mode"])
        #expect(arguments == ["--disable", "shell_tool", "--disable", "hooks", "-c", "notify=[]", "-c", #"web_search="disabled""#])
    }

    @Test("用户配置的 MCP 服务器按名字逐个关掉，名字带点号也行；没有时不带配置")
    func threadConfig() throws {
        let config = CodexLockdown.threadConfig(mcpServers: ["node_repl", "computer-use", "a.b"])
        let servers = try #require(config["mcp_servers"] as? [String: Any])
        #expect(Set(servers.keys) == ["node_repl", "computer-use", "a.b"])
        #expect((servers["a.b"] as? [String: Any])?["enabled"] as? Bool == false)
        #expect(CodexLockdown.threadConfig(mcpServers: []).isEmpty)
    }

    // MARK: - 请求

    @Test("系统提示、历史、当轮提问和截图分开")
    func request() {
        let request = CodexRequest(messages: [
            ["role": "system", "content": "课件"],
            ["role": "user", "content": "第一问"],
            ["role": "assistant", "content": "第一答"],
            ["role": "user", "content": [
                ["type": "text", "text": "第二问"],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,AAAA"]],
            ]],
        ])
        #expect(request.instructions == "课件")
        #expect(request.history == [.init(role: "user", text: "第一问"), .init(role: "assistant", text: "第一答")])
        #expect(request.text == "第二问")
        #expect(request.images == ["data:image/jpeg;base64,AAAA"])
    }

    @Test("历史转成 Responses 格式，当轮提问文字在前、截图在后")
    func requestPayload() throws {
        let request = CodexRequest(instructions: "s", history: [.init(role: "user", text: "q"), .init(role: "assistant", text: "a")],
                                   text: "now", images: ["data:x"])
        let items = request.historyItems
        #expect(items[0]["role"] as? String == "user")
        #expect((items[0]["content"] as? [[String: Any]])?.first?["type"] as? String == "input_text")
        #expect((items[1]["content"] as? [[String: Any]])?.first?["type"] as? String == "output_text")
        let input = request.input
        #expect(input.count == 2)
        #expect(input[0]["type"] as? String == "text" && input[0]["text"] as? String == "now")
        #expect(input[1]["type"] as? String == "image" && input[1]["url"] as? String == "data:x")
    }

    @Test("没有系统提示时用简短的默认说明")
    func fallbackInstructions() {
        let request = CodexRequest(messages: [["role": "user", "content": "ping"]])
        #expect(request.instructions == CodexRequest.fallbackInstructions)
        #expect(request.history.isEmpty)
        #expect(request.text == "ping")
    }

    // MARK: - 通知

    private func content(_ signal: CodexSignal) -> String? {
        if case .event(.content(let text)) = signal { return text }
        return nil
    }

    @Test("回答和思考的增量转成 StreamEvent")
    func deltas() {
        #expect(content(CodexEvents.signal(method: "item/agentMessage/delta", params: ["delta": "你好"])) == "你好")
        if case .event(.reasoning(let text)) = CodexEvents.signal(method: "item/reasoning/summaryTextDelta", params: ["delta": "想"]) {
            #expect(text == "想")
        } else {
            Issue.record("思考摘要没有转成 reasoning")
        }
    }

    @Test("出现工具调用就停，包括分派子代理；回答、思考这类条目照常")
    func toolItems() {
        // 子代理的两种条目是 0.177.3 实测到的（plan.md #23）
        for blocked in ["mcpToolCall", "commandExecution", "fileChange", "subAgentActivity", "collabAgentToolCall"] {
            if case .toolUse(let kind) = CodexEvents.signal(method: "item/started", params: ["item": ["type": blocked]]) {
                #expect(kind == blocked)
            } else {
                Issue.record("\(blocked) 没有被拦下")
            }
        }
        // 子代理单独说明：叫用户换个说法再问
        #expect(CodexError.toolUse("subAgentActivity").errorDescription != CodexError.toolUse("mcpToolCall").errorDescription)
        for allowed in ["agentMessage", "reasoning", "userMessage"] {
            guard case .ignored = CodexEvents.signal(method: "item/started", params: ["item": ["type": allowed]]) else {
                Issue.record("\(allowed) 被当成了工具调用")
                continue
            }
        }
    }

    @Test("用量：inputTokens 含缓存命中，和其他服务商的 prompt 一致；订阅不计价；带上模型的上下文窗口")
    func usage() throws {
        let last: [String: Any] = ["inputTokens": 9_681, "cachedInputTokens": 9_600, "outputTokens": 12, "reasoningOutputTokens": 0]
        let signal = CodexEvents.signal(method: "thread/tokenUsage/updated", params: ["tokenUsage": [
            "last": last, "total": ["inputTokens": 1], "modelContextWindow": 258_400,
        ]])
        guard case .usage(let usage, let window) = signal else { Issue.record("没有转成用量"); return }
        #expect(usage == TokenUsage(prompt: 9_681, completion: 12, cacheHit: 9_600, cacheWrite: nil, cost: nil))
        #expect(window == 258_400)
        // 没报告窗口（字段为空或 0）时不记
        for tokenUsage: [String: Any] in [["last": last], ["last": last, "modelContextWindow": 0]] {
            guard case .usage(_, let window) = CodexEvents.signal(method: "thread/tokenUsage/updated", params: ["tokenUsage": tokenUsage]) else {
                Issue.record("没有转成用量"); continue
            }
            #expect(window == nil)
        }
    }

    @Test("一轮结束、被停止、失败")
    func completion() {
        guard case .completed = CodexEvents.signal(method: "turn/completed", params: ["turn": ["status": "completed"]]) else {
            Issue.record("completed"); return
        }
        guard case .interrupted = CodexEvents.signal(method: "turn/completed", params: ["turn": ["status": "interrupted"]]) else {
            Issue.record("interrupted"); return
        }
        let failed = CodexEvents.signal(method: "turn/completed", params: ["turn": [
            "status": "failed", "error": ["message": "refresh token was revoked", "codexErrorInfo": "unauthorized"],
        ]])
        guard case .failed(let error) = failed else { Issue.record("failed"); return }
        #expect(error == .unauthorized("refresh token was revoked"))
    }

    @Test("Codex 会自己重试的错误不处理，不重试的报给用户")
    func errorNotification() {
        guard case .ignored = CodexEvents.signal(method: "error", params: ["willRetry": true, "error": ["message": "x"]]) else {
            Issue.record("会重试的错误不该中断"); return
        }
        guard case .failed(let error) = CodexEvents.signal(method: "error", params: [
            "willRetry": false, "error": ["message": "slow down", "codexErrorInfo": "usageLimitExceeded"],
        ]) else { Issue.record("不重试的错误要报"); return }
        #expect(error == .usageLimit("slow down"))
    }

    @Test("错误分类：codexErrorInfo 可能是字符串，也可能是对象")
    func errorKinds() {
        #expect(CodexError(info: "contextWindowExceeded", message: "m") == .contextWindow("m"))
        #expect(CodexError(info: "rateLimitExceeded", message: "m") == .usageLimit("m"))
        #expect(CodexError(info: ["httpConnectionFailed": ["httpStatusCode": 502]], message: "m") == .server("m"))
        #expect(CodexEvents.isAuthFailure("Your access token could not be refreshed"))
        #expect(!CodexEvents.isAuthFailure("rate limits are not available for API key accounts"))
    }

    @Test("模型列表：不显示隐藏的，默认模型记为推荐，带上版本号")
    func listing() {
        let efforts: [[String: Any]] = ["low", "medium", "max", "ultra"].map { ["reasoningEffort": $0, "description": "…"] }
        let listing = CodexEvents.listing([
            ["id": "gpt-a", "hidden": false, "isDefault": false, "inputModalities": ["text"]],
            ["id": "gpt-b", "hidden": false, "isDefault": true, "inputModalities": ["text", "image"], "supportedReasoningEfforts": efforts],
            ["id": "gpt-hidden", "hidden": true, "isDefault": false],
            ["id": "gpt-bare"],
        ], version: CodexVersion(major: 0, minor: 172, patch: 0))
        #expect(listing.names == ["gpt-a", "gpt-b", "gpt-bare"])
        #expect(listing.preferred == "gpt-b")
        #expect(listing.infos["gpt-a"]?.acceptsImages == false)
        #expect(listing.infos["gpt-a"]?.efforts == nil)
        #expect(listing.infos["gpt-b"]?.acceptsImages == true)
        // 原样记下，用时才只取 Docent 认识的
        #expect(listing.infos["gpt-b"]?.efforts == ["low", "medium", "max", "ultra"])
        #expect(listing.infos["gpt-bare"] == nil)
        #expect(listing.detail == "Codex CLI 0.172.0")
    }

    @Test("比验证过的版本新时照常使用，只在测试连接里提示")
    func unverifiedVersion() throws {
        let verified = CodexEvents.listing([], version: CodexVersion.verified)
        #expect(verified.detail == "Codex CLI \(CodexVersion.verified)")
        var newer = CodexVersion.verified
        newer.patch += 1
        let detail = try #require(CodexEvents.listing([], version: newer).detail)
        #expect(detail.hasPrefix("Codex CLI \(newer)") && detail.count > "Codex CLI \(newer)".count)
    }

    @Test("订阅额度：5 小时和每周两个窗口")
    func allowance() {
        let text = CodexEvents.allowance(in: ["rateLimits": ["primary": ["usedPercent": 2], "secondary": ["usedPercent": 5]]])
        #expect(text?.contains("2") == true && text?.contains("5") == true)
        #expect(CodexEvents.allowance(in: [:]) == nil)
    }

    // MARK: - 线程复用

    private func turn(_ history: [CodexRequest.Message], _ text: String, images: Int = 0, instructions: String = "课件") -> CodexRequest {
        CodexRequest(instructions: instructions, history: history, text: text, images: Array(repeating: "data:x", count: images))
    }

    private func entry(_ id: String, model: String = "m", images: Int = 0, defaultEffort: String? = "medium",
                       effort: String? = "medium") -> CodexThreadBook.Entry {
        .init(threadID: id, instructions: "课件", model: model, transcript: [], images: images, defaultEffort: defaultEffort, effort: effort)
    }

    private let firstTurn: [CodexRequest.Message] = [.init(role: "user", text: "问1"), .init(role: "assistant", text: "答1")]

    @Test("下一个请求的历史正好是线程的历史加回答时，接着用同一个线程")
    func reuse() {
        var book = CodexThreadBook()
        let first = turn([], "问1")
        #expect(book.checkout(first, model: "m", effort: nil) == nil)
        _ = book.checkin(entry("t1"), request: first, reply: "答1")
        let second = turn(firstTurn, "问2")
        #expect(book.checkout(second, model: "m", effort: nil)?.threadID == "t1")
        // 拿出来之后，同时来的请求不会再用它
        #expect(book.checkout(second, model: "m", effort: nil) == nil)
    }

    @Test("系统提示、模型或历史对不上时开新线程")
    func noReuse() {
        var book = CodexThreadBook()
        _ = book.checkin(entry("t1"), request: turn([], "问1"), reply: "答1")
        #expect(book.checkout(turn(firstTurn, "问2", instructions: "加了学习记录的课件"), model: "m", effort: nil) == nil)
        #expect(book.checkout(turn(firstTurn, "问2"), model: "other", effort: nil) == nil)
        #expect(book.checkout(turn([.init(role: "user", text: "问1"), .init(role: "assistant", text: "改过的答")], "问2"),
                              model: "m", effort: nil) == nil)
        #expect(book.checkout(turn(firstTurn, "问2"), model: "m", effort: nil)?.threadID == "t1")
    }

    @Test("思考强度对之后每一轮都生效：要“默认”时改回线程开始时的强度；不知道默认是什么时不复用")
    func sticky() {
        // 自动讲解把强度压到 low 之后，手动提问要“默认”：显式改回 medium
        let lowered = entry("t", defaultEffort: "medium", effort: "low")
        #expect(CodexThreadBook.revert(lowered) == "medium")
        #expect(CodexThreadBook.canUse(lowered, effort: nil))
        // 没被改过：不用发
        #expect(CodexThreadBook.revert(entry("t")) == nil)
        // 读不出默认强度、又被改过：没法改回去，不复用；指定了强度则照样复用
        let unknown = entry("t", defaultEffort: nil, effort: "low")
        #expect(!CodexThreadBook.canUse(unknown, effort: nil))
        #expect(CodexThreadBook.canUse(unknown, effort: "high"))

        var book = CodexThreadBook()
        _ = book.checkin(unknown, request: turn([], "问1"), reply: "答1")
        #expect(book.checkout(turn(firstTurn, "问2"), model: "m", effort: nil) == nil)
        #expect(book.checkout(turn(firstTurn, "问2"), model: "m", effort: "high")?.threadID == "t")
    }

    // MARK: - 思考强度

    @Test("默认强度：用户配置里是 ultra、persistent 这类 agent 模式时改成中，并在第一轮发出；认识的原样沿用")
    func threadEffort() {
        for reported in ["low", "medium", "xhigh", "max"] {
            let (effort, override) = CodexEffort.threadDefault(reported: reported)
            #expect(effort == reported && override == nil)
        }
        for reported in ["ultra", "persistent", "someday-new"] {
            let (effort, override) = CodexEffort.threadDefault(reported: reported)
            #expect(effort == "medium" && override == "medium")
        }
        let (effort, override) = CodexEffort.threadDefault(reported: nil)
        #expect(effort == nil && override == nil)
        #expect(!CodexEffort.known.contains("auto"))

        // 改成中之后记进账本的就是中：之后要“默认”时不会改回 ultra
        let thread = entry("t", defaultEffort: "medium", effort: "medium")
        #expect(CodexThreadBook.revert(thread) == nil)
    }

    @Test("选的强度这个模型不支持时降到支持的；模型没声明、选“默认”时原样")
    func supportedEffort() {
        let all = ["low", "medium", "high", "xhigh", "max", "ultra"]
        #expect(CodexEffort.supported(.max, advertised: all) == .max)
        #expect(CodexEffort.supported(.max, advertised: ["low", "medium", "high"]) == .high)
        #expect(CodexEffort.supported(.low, advertised: ["medium", "high"]) == .medium)
        #expect(CodexEffort.supported(.auto, advertised: ["medium"]) == .auto)
        #expect(CodexEffort.supported(.xhigh, advertised: nil) == .xhigh)
        // 只声明了 Docent 不认识的强度：不限制
        #expect(CodexEffort.supported(.high, advertised: ["ultra", "persistent"]) == .high)
    }

    @Test("截图攒多了换新线程，免得实际用量超出预算")
    func imageLimit() {
        var book = CodexThreadBook()
        var history: [CodexRequest.Message] = []
        for index in 0..<CodexThreadBook.imageLimit {
            let request = turn(history, "问\(index)", images: 1)
            let previous = book.checkout(request, model: "m", effort: nil)
            #expect(index == 0 || previous?.threadID == "t")
            _ = book.checkin(previous ?? entry("t"), request: request, reply: "答\(index)")
            history += [.init(role: "user", text: "问\(index)"), .init(role: "assistant", text: "答\(index)")]
        }
        #expect(book.checkout(turn(history, "再问", images: 1), model: "m", effort: nil) == nil)
        #expect(book.checkout(turn(history, "不带截图"), model: "m", effort: nil)?.threadID == "t")
    }

    @Test("线程多了让最久没用的退出")
    func capacity() {
        var book = CodexThreadBook()
        var evicted: [String] = []
        for index in 0...CodexThreadBook.capacity {
            evicted += book.checkin(entry("t\(index)"), request: turn([], "问\(index)"), reply: "答")
        }
        #expect(evicted == ["t0"])
        #expect(book.entries.count == CodexThreadBook.capacity)
    }

    // MARK: - 设置

    @Test("Codex 不在「接口类型」菜单里，思考强度只发它支持的")
    func preset() {
        #expect(!ProviderPreset.httpCases.contains(.codex))
        #expect(ProviderPreset.allCases.contains(.codex))
        #expect(ProviderPreset.codex.reasoningEfforts == [.auto, .low, .medium, .high, .xhigh, .max])
        #expect(ProviderPreset.codex.baseURL.isEmpty)
    }

    @Test("Codex 服务商不要 Key；上下文预算扣掉 Codex 自带的开销")
    @MainActor
    func settings() throws {
        let name = "DocentTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        let http = try #require(settings.addProvider(.openRouter))
        let codex = try #require(settings.addProvider(.codex))
        #expect(settings.hasKey(for: codex.id))
        #expect(settings.contextTokenBudget(http.id, "m") - settings.contextTokenBudget(codex.id, "m") == AppSettings.codexOverhead)
        let config = settings.connection
        #expect(config.kind == .codex)
        #expect(settings.inputBudget(config, maxOutput: 0, overhead: 0, floor: 0)
            == settings.inputBudget(settings.connection(for: .chat).withProvider(http.id), maxOutput: 0, overhead: 0, floor: 0) - AppSettings.codexOverhead)
    }
}

// MARK: - 新模型（plan.md #23）

@Suite("Codex 新模型")
@MainActor
struct CodexModelsTests {
    private func withSettings(_ body: (AppSettings) throws -> Void) throws {
        let name = "DocentTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(AppSettings(defaults: defaults))
    }

    private func listing(_ names: [String], preferred: String? = nil) -> ModelListing {
        var listing = ModelListing(names: names)
        listing.preferred = preferred
        return listing
    }

    @Test("「新」模型：原来列表里没有的，加上之前没看过、还在列表里的；推荐的在前；第一次取列表不算新")
    func newModelsRule() {
        #expect(AppSettings.newModels(known: [], unseen: [], fetched: ["a", "b"], preferred: "a").isEmpty)
        #expect(AppSettings.newModels(known: ["a"], unseen: [], fetched: ["a"], preferred: "a").isEmpty)
        #expect(AppSettings.newModels(known: ["a"], unseen: ["x", "gone"], fetched: ["b", "a", "c", "x"], preferred: "c")
            == ["c", "x", "b"])
    }

    @Test("后台刷新出新模型：菜单标「新」，不换掉已选的模型；从菜单里选过模型、或者忽略之后不再标")
    func refresh() throws {
        try withSettings { settings in
            let codex = try #require(settings.addProvider(.codex))
            settings.applyListing(listing(["gpt-6.2-sol", "gpt-6-luna"], preferred: "gpt-6.2-sol"), to: codex.id, chooseDefault: true)
            #expect(settings.activeProvider.model == "gpt-6.2-sol")
            #expect(settings.activeProvider.newModels.isEmpty)

            settings.apply(.models(providerID: codex.id, listing(["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-luna"], preferred: "gpt-6.3-astra")))
            #expect(settings.activeProvider.model == "gpt-6.2-sol")
            #expect(settings.activeProvider.fetchedModels.first == "gpt-6.3-astra")
            #expect(settings.activeProvider.newModels == ["gpt-6.3-astra"])
            #expect(settings.modelMenuDetail(codex.id, "gpt-6.3-astra") == tr("新", "New"))
            #expect(settings.modelMenuDetail(codex.id, "gpt-6-luna") == nil)

            settings.chooseModel("gpt-6.3-astra")
            #expect(settings.activeProvider.model == "gpt-6.3-astra")
            #expect(settings.activeProvider.newModels.isEmpty)

            settings.apply(.models(providerID: codex.id, listing(["gpt-7", "gpt-6.3-astra"], preferred: "gpt-7")))
            #expect(settings.activeProvider.newModels == ["gpt-7"])
            settings.dismissNewModels(for: codex.id)
            #expect(settings.activeProvider.newModels.isEmpty)
            #expect(settings.activeProvider.model == "gpt-6.3-astra")
        }
    }

    @Test("后台刷新只记给 Codex 服务商；HTTP 服务商测试连接不标「新」")
    func onlyCodex() throws {
        try withSettings { settings in
            let http = try #require(settings.addProvider(.openRouter))
            settings.applyListing(listing(["a"]), to: http.id, chooseDefault: true)
            settings.applyListing(listing(["b", "a"]), to: http.id, chooseDefault: true)
            #expect(settings.providers.first { $0.id == http.id }?.newModels.isEmpty == true)
            settings.apply(.models(providerID: http.id, listing(["c"])))
            #expect(settings.providers.first { $0.id == http.id }?.fetchedModels == ["b", "a"])
        }
    }

    @Test("Codex 报告的上下文窗口按模型记下；测试连接不清掉；手动设置的仍然优先；别的服务商不记")
    func contextWindow() throws {
        try withSettings { settings in
            let codex = try #require(settings.addProvider(.codex))
            #expect(settings.contextWindow(codex.id, "gpt-6.3-astra") == AppSettings.defaultContextWindow)
            settings.apply(.contextWindow(providerID: codex.id, model: "gpt-6.3-astra", tokens: 258_400))
            #expect(settings.contextWindow(codex.id, "gpt-6.3-astra") == 258_400)
            #expect(settings.contextWindow(codex.id, "gpt-6-luna") == AppSettings.defaultContextWindow)

            settings.applyListing(listing(["gpt-6.3-astra"]), to: codex.id, chooseDefault: true)
            #expect(settings.contextWindow(codex.id, "gpt-6.3-astra") == 258_400)

            settings.updateProvider(codex.id) { $0.contextWindow = 200_000 }
            #expect(settings.contextWindow(codex.id, "gpt-6.3-astra") == 200_000)

            let http = try #require(settings.addProvider(.openRouter))
            settings.learnContextWindow(300_000, providerID: http.id, model: "x")
            #expect(settings.contextWindow(http.id, "x") == AppSettings.defaultContextWindow)
        }
    }

    @Test("选的强度这个 Codex 模型不支持时，请求里降到它支持的；按任务降低强度之后也一样")
    func effortClamp() throws {
        try withSettings { settings in
            let codex = try #require(settings.addProvider(.codex))
            var models = listing(["small", "big"])
            models.infos["small"] = ModelInfo(efforts: ["medium", "high"])
            models.infos["big"] = ModelInfo(efforts: ["low", "medium", "high", "xhigh", "max", "ultra"])
            settings.applyListing(models, to: codex.id, chooseDefault: false)
            settings.activeProvider.reasoningEffort = .max
            settings.chooseModel("small")
            #expect(settings.connection.reasoningEffort == .high)
            settings.chooseModel("big")
            #expect(settings.connection.reasoningEffort == .max)
            settings.activeProvider.reasoningEffort = .auto
            #expect(settings.connection.reasoningEffort == .auto)

            // 有上限的任务跟随“讲解与提问”时先压到上限，再按模型支持的调整
            let task = ModelTask.record
            #expect(task.effortCap == .low)
            settings.chooseModel("small")
            #expect(settings.connection(for: task).reasoningEffort == .medium)
            settings.chooseModel("big")
            #expect(settings.connection(for: task).reasoningEffort == .low)
        }
    }
}

private extension ConnectionConfig {
    func withProvider(_ id: UUID) -> ConnectionConfig {
        var copy = self
        copy.providerID = id
        return copy
    }
}
