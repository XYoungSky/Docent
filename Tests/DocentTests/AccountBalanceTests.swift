import Foundation
import Testing
@testable import Docent

/// 剩余额度：地址、解析和显示。样例取自 DeepSeek、Kimi 的官方文档，Kimi Code 的取自 kimi-cli 源码里认得的字段。
@Suite("剩余额度")
struct AccountBalanceTests {
    private func parse(_ json: String, _ kind: ProviderPreset, _ url: String? = nil) throws -> AccountBalance {
        try AccountBalance.parse(Data(json.utf8), kind: kind, baseURL: url ?? kind.baseURL)
    }

    private func config(_ kind: ProviderPreset, _ url: String) -> ConnectionConfig {
        ConnectionConfig(providerID: UUID(), kind: kind, baseURL: url, apiKey: "k", model: "m", thinking: true)
    }

    @Test("DeepSeek：币种和金额按接口给的显示")
    func deepSeek() throws {
        let balance = try parse(#"""
        {"is_available": true, "balance_infos": [{"currency": "CNY", "total_balance": "110.00", "granted_balance": "10.00", "topped_up_balance": "100.00"}]}
        """#, .deepSeek)
        #expect(balance.summary == "¥110.00")
        #expect(balance.detail()?.contains("¥100.00") == true && balance.detail()?.contains("¥10.00") == true)
        #expect(!balance.isLow)
    }

    @Test("DeepSeek：两个币种都列出；余额不足时提示")
    func deepSeekCurrencies() throws {
        let balance = try parse(#"""
        {"is_available": false, "balance_infos": [{"currency": "CNY", "total_balance": "0.00"}, {"currency": "USD", "total_balance": "0.10"}]}
        """#, .deepSeek)
        #expect(balance.summary == "¥0.00 · $0.10")
        #expect(balance.isLow)
    }

    @Test("Kimi 开放平台：接口没有币种，国内站是人民币，国际站是美元，其他地址只显示数字", arguments: [
        ("https://api.moonshot.cn/v1", "¥49.59"), ("https://api.moonshot.ai/v1", "$49.59"), ("https://proxy.example.com/v1", "49.59"),
    ])
    func kimiPlatform(_ url: String, _ expected: String) throws {
        let balance = try parse(#"""
        {"code": 0, "data": {"available_balance": 49.58894, "voucher_balance": 46.58893, "cash_balance": 3.00001}, "scode": "0x0", "status": true}
        """#, .kimiPlatform, url)
        #expect(balance.summary == expected)
    }

    @Test("Kimi 开放平台：欠费时现金为负，可用余额不大于 0 不能调用")
    func kimiOwed() throws {
        let balance = try parse(#"{"data": {"available_balance": 0, "voucher_balance": 0, "cash_balance": -2.5}}"#, .kimiPlatform)
        #expect(balance.isLow)
        #expect(balance.detail()?.contains("-¥2.50") == true)
    }

    @Test("Kimi Code：周额度和限时额度，数字可能写成字符串，可能只有 used 或 remaining")
    func kimiCode() throws {
        let balance = try parse(#"""
        {"usage": {"limit": "100", "used": "28", "resetTime": "2030-01-08T00:00:00.123456789Z"},
         "limits": [{"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"}, "detail": {"limit": 50, "remaining": 45, "resetTime": "2030-01-01T03:00:00Z"}},
                    {"detail": {"foo": 1}}]}
        """#, .kimiCode)
        guard case .quota(let items) = balance else { Issue.record("应该是限额"); return }
        #expect(items.count == 2, "认不出的跳过")
        #expect(items[0].minutes == nil && items[0].remaining == 72 && items[0].resets != nil)
        #expect(items[1].minutes == 300 && items[1].fraction == 0.9)
        let now = try #require(ISO8601DateFormatter().date(from: "2030-01-01T00:00:00Z"))
        let detail = try #require(balance.detail(now: now))
        #expect(detail.contains("72 / 100") && detail.contains("45 / 50") && detail.contains("7") && detail.contains("3"))
        #expect(!balance.isLow)
    }

    @Test("读不出额度时报错，不显示成 0")
    func unreadable() {
        for (json, kind) in [("{}", ProviderPreset.deepSeek), (#"{"data": {}}"#, .kimiPlatform), (#"{"usage": {}}"#, .kimiCode), ("oops", .deepSeek)] {
            #expect(throws: AccountBalance.Failure.unreadable) { try parse(json, kind) }
        }
    }

    @Test("查询地址：始终在用户填的主机上；DeepSeek 的不在 /v1 下面")
    func endpoints() throws {
        func url(_ kind: ProviderPreset, _ base: String) throws -> String? {
            guard let target = OpenAIClient.balanceEndpoint(config(kind, base)) else { return nil }
            return try OpenAIClient.endpoint(target.base, target.path).absoluteString
        }
        #expect(try url(.deepSeek, "https://api.deepseek.com") == "https://api.deepseek.com/user/balance")
        #expect(try url(.deepSeek, "https://api.deepseek.com/v1/") == "https://api.deepseek.com/user/balance")
        #expect(try url(.deepSeek, "https://api.deepseek.com/v1/chat/completions") == "https://api.deepseek.com/user/balance")
        #expect(try url(.deepSeek, "https://proxy.example.com/ds/v1") == "https://proxy.example.com/ds/user/balance")
        #expect(try url(.kimiPlatform, "https://api.moonshot.cn/v1") == "https://api.moonshot.cn/v1/users/me/balance")
        #expect(try url(.kimiCode, "https://api.kimi.com/coding/v1") == "https://api.kimi.com/coding/v1/usages")
        #expect(try url(.openRouter, "https://openrouter.ai/api/v1") == nil)
        for kind in ProviderPreset.allCases {
            #expect(kind.hasBalance == (OpenAIClient.balanceEndpoint(config(kind, "https://a.b/v1")) != nil))
        }
    }
}
