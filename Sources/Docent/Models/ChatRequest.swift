import Foundation

// 讲解面板（`ChatController`）和录音问答（`LectureChatController`）共用的请求部分（v2.3 从 ChatController 抽出）：
// 一次请求的可调整项、组装好的请求、出错后调整参数重试、成功后记下学到的限制。两边按同样的规则学习，
// 学到的限制按模型记在设置里，两边都用得上。

/// 一次请求的可调整项。请求因参数问题被拒绝时，按 `ChatRecovery.retry` 调整后重试。
struct ChatAttempt {
    var withImage = true
    var sendMaxTokens = true
    /// 上下文超长又读不出真实上限时，按比例缩小预算。
    var budgetScale = 1.0
    var retries = 0
    /// 原因不明时试探着去掉了截图 / max_tokens：重试成功后才记下来，避免误判后永久生效。
    var guessedNoVision = false
    var guessedNoMaxTokens = false
}

/// 已经组装好的请求，以及出错时判断原因、成功后校准估算需要的信息。
struct ChatPreparedRequest {
    var body: Data
    var optionalParameters: [String]
    var maxTokens: Int?
    var sentImage: Bool
    /// 不含截图的 token 估算（未经校准）。
    var estimatedTokens: Int
}

@MainActor
enum ChatRecovery {
    /// 没有学到上限时 max_tokens 最多发这么多：足够长的回答，又不至于在按 max_tokens 计算限额的服务上占用太多。
    static let defaultMaxOutput = 32_768

    /// 这个连接的 max_tokens 上限。思考也算在 max_tokens 里：DeepSeek 选「最高」时想得很长（它自己的默认值是 128K），
    /// 仍按 32K 发，可能还没开始回答就被截断。
    static func maxOutput(for config: ConnectionConfig) -> Int {
        config.kind == .deepSeek && config.sentEffort == .max ? 65_536 : defaultMaxOutput
    }

    /// max_tokens：把上下文窗口里输入用剩的部分留给回答（留 10% 余量），并受这个模型已知的上限约束。
    /// 不发送时服务商用自己的默认值，往往远小于留出的空间，回答容易被截断。
    /// - Parameter estimatedInput: 不含截图的输入估算（未经校准）。
    static func maxTokens(estimatedInput: Int, hasImage: Bool, attempt: ChatAttempt, config: ConnectionConfig,
                          settings: AppSettings) -> Int? {
        let quirks = settings.quirks(config.providerID, config.model)
        guard attempt.sendMaxTokens, quirks.maxOutput != 0 else { return nil }
        let window = settings.contextWindow(config.providerID, config.model)
        let input = Int(Double(estimatedInput) * (quirks.tokenScale ?? 1)) + (hasImage ? TokenEstimate.image : 0)
        let room = window - input * 11 / 10 - 512
        let cap = settings.outputCap(config.providerID, config.model, limit: quirks.maxOutput ?? maxOutput(for: config))
        return room >= 1_024 ? min(room, cap) : nil
    }

    /// 请求因参数问题被拒绝（400 类）时，判断原因并给出调整后的重试；不该重试时返回 nil。
    /// 原因明确的（图片、上下文超长、max_tokens、不认识的参数）立即记下；原因不明的先试探，成功后再记。
    static func retry(after error: Error, config: ConnectionConfig, attempt: ChatAttempt, request: ChatPreparedRequest?,
                      settings: AppSettings) -> ChatAttempt? {
        guard attempt.retries < 3, let apiError = error as? APIError, apiError.isBadRequest, let request else { return nil }
        let model = config.model
        var next = attempt
        next.retries += 1
        next.guessedNoVision = false
        next.guessedNoMaxTokens = false
        switch apiError.requestProblem(sentParameters: request.optionalParameters, maxTokens: request.maxTokens) {
        case .image:
            guard request.sentImage else { return nil }
            settings.markNoVision(model)
            next.withImage = false
        case .contextLength(let limit):
            // 读到了真实上限就按它重算；否则（多半是本地估算偏低）缩小预算
            if limit.map({ settings.recordContextLimit($0, config.providerID, model) }) != true {
                guard next.budgetScale > 0.3 else { return nil }
                next.budgetScale *= 0.7
            }
        case .maxTokens(let limit):
            guard request.maxTokens != nil else { return nil }
            settings.updateQuirks(config.providerID, model) { $0.maxOutput = limit ?? 0 }
        case .unsupported(let parameter):
            settings.updateQuirks(config.providerID, model) { $0.omit.append(parameter) }
        case nil:
            // 原因不明：依次试探去掉截图、去掉 max_tokens（每次只改一项，才知道是哪一项的问题）
            if request.sentImage && !attempt.guessedNoVision && attempt.withImage {
                next.withImage = false
                next.guessedNoVision = true
            } else if request.maxTokens != nil {
                next.withImage = attempt.guessedNoVision ? true : attempt.withImage
                next.sendMaxTokens = false
                next.guessedNoMaxTokens = true
            } else {
                return nil
            }
        }
        return next
    }

    /// 请求成功后：确认试探的结果，并用真实的 prompt token 数校准估算。
    static func learn(from reply: ChatMessage, config: ConnectionConfig, attempt: ChatAttempt, request: ChatPreparedRequest?,
                      settings: AppSettings) {
        guard !reply.content.isEmpty else { return }
        if attempt.guessedNoVision { settings.markNoVision(config.model) }
        if attempt.guessedNoMaxTokens { settings.updateQuirks(config.providerID, config.model) { $0.maxOutput = 0 } }
        // 截图的 token 数各家算法差别很大，只用不带截图的请求来校准。
        // Codex CLI 的用量里还有它自带的几千 token，和课件长短无关，按比例校准会越校越偏，不校准
        if let request, !request.sentImage, !config.kind.isCodex, let usage = reply.usage {
            settings.calibrate(config.providerID, config.model, actual: usage.prompt, estimate: request.estimatedTokens)
        }
    }
}

extension ChatMessage {
    /// 交给讲解区网页（`window.Chat`）显示的内容。两个面板用同一个网页，字段要一致。
    func webPayload(streaming: Bool, status: String?) -> [String: Any] {
        var dict: [String: Any] = [
            "id": id.uuidString,
            "role": role.rawValue,
            "content": content,
            "auto": isAuto,
            "streaming": streaming,
            "stopped": stopped,
            "truncated": truncated == true,
        ]
        if let reasoning { dict["reasoning"] = reasoning }
        if let page { dict["page"] = page }
        if let model, !model.isEmpty { dict["model"] = model }
        if let selection { dict["selection"] = selection }
        if let error { dict["error"] = error }
        if let status { dict["status"] = status }
        if let usage {
            dict["usage"] = ["prompt": usage.prompt, "completion": usage.completion, "cacheHit": usage.cacheHit ?? 0,
                             "cacheWrite": usage.cacheWrite ?? 0]
        }
        return dict
    }
}
