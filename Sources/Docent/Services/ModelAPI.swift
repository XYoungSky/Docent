import Foundation

/// 发请求的入口：按服务商的接口类型交给 HTTP（OpenAI 格式，`OpenAIClient`）或本机 Codex CLI（`CodexHost`）。
///
/// 请求体都由 `OpenAIClient.makeBody` 组装，组装请求的代码（`PromptBuilder`、`ChatController` 等）不用区分两者；
/// Codex 只从请求体里取出消息，见 `CodexRequest`。两边吐出同样的 `StreamEvent`。
enum ModelAPI {
    static func stream(config: ConnectionConfig, body: Data) -> AsyncThrowingStream<StreamEvent, Error> {
        config.kind == .codex
            ? CodexHost.shared.stream(config: config, body: body)
            : OpenAIClient.stream(config: config, body: body)
    }

    static func testConnection(config: ConnectionConfig) async throws -> ConnectionCheck {
        config.kind == .codex
            ? .models(try await CodexHost.shared.listModels(config: config))
            : try await OpenAIClient.testConnection(config: config)
    }

    /// 账户的剩余额度；`ProviderPreset.hasBalance` 的服务商才有（Codex 的订阅额度在「测试连接」里显示）。
    static func balance(config: ConnectionConfig) async throws -> AccountBalance {
        try await OpenAIClient.balance(config: config)
    }
}
