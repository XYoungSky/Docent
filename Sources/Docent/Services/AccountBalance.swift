import Foundation
import Observation

// 服务商账户的剩余额度（v2.4.2，plan.md #24）。
//
// - DeepSeek：`GET /user/balance`，币种由接口给出（CNY / USD）。
// - Kimi 开放平台：`GET /v1/users/me/balance`，接口不带币种；文档写明国内站是人民币元、国际站是美元，按地址判断。
// - Kimi Code：`GET /coding/v1/usages`，会员的周额度和几小时一轮的限额，没有单位。这个接口没有公开文档，
//   字段按官方 kimi-cli 的源码（ui/shell/usage.py）读，认不出的就跳过。
//
// 只向用户填的地址要，不会换成官方地址：经代理访问时填的是代理的 Key，不能发给别家。

/// 查到的剩余额度。
enum AccountBalance: Equatable, Sendable {
    /// 按量付费的余额，一个币种一项。
    case money([Money])
    /// 会员订阅的限额，一个时间窗口一项。
    case quota([Quota])

    struct Money: Equatable, Sendable {
        /// 币种代码（CNY、USD）；接口没说、也判断不出来时为空，只显示数字。
        var currency: String?
        var total: String
        /// 充值的部分（Kimi 的现金余额，可能为负：欠费）。
        var cash: String?
        /// 赠送的部分（Kimi 的代金券）。
        var granted: String?
        /// 够不够继续调用接口。
        var usable = true

        /// 带单位的金额，例如 ¥110.00。
        static func label(_ amount: String, _ currency: String?) -> String {
            guard let currency, !currency.isEmpty else { return amount }
            let symbol = ["CNY": "¥", "USD": "$"][currency.uppercased()]
            guard let symbol else { return amount + " " + currency }
            return amount.hasPrefix("-") ? "-" + symbol + amount.dropFirst() : symbol + amount
        }
    }

    struct Quota: Equatable, Sendable {
        /// 接口给的名字；没给时按时间窗口起名。
        var name: String?
        /// 限额的时间窗口（分钟）；为空表示一周的总额度。
        var minutes: Int?
        var limit: Int
        var remaining: Int
        var resets: Date?

        var fraction: Double { limit > 0 ? min(max(Double(remaining) / Double(limit), 0), 1) : 0 }

        var title: String {
            if let name { return name }
            guard let minutes else { return tr("本周", "This week") }
            if minutes % 1_440 == 0 { return tr("\(minutes / 1_440) 天", "\(minutes / 1_440) d") }
            if minutes % 60 == 0 { return tr("\(minutes / 60) 小时", "\(minutes / 60) h") }
            return tr("\(minutes) 分钟", "\(minutes) min")
        }
    }

    enum Failure: LocalizedError, Equatable {
        /// 接口返回了，但里面没有认得出的额度。
        case unreadable
        /// 这个地址不提供余额查询（多半是代理）。
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unreadable: tr("没有读出额度，接口的格式可能变了", "Couldn't read the balance; the API's format may have changed")
            case .unavailable: tr("这个地址不提供额度查询", "This URL doesn't offer balance lookup")
            }
        }
    }

    // MARK: - 显示

    /// 剩余多少，一行。
    var summary: String {
        switch self {
        case .money(let items):
            items.map { Money.label($0.total, $0.currency) }.joined(separator: " · ")
        case .quota(let items):
            items.map { tr("\($0.title)剩 ", "\($0.title): ") + StatsFormat.percent($0.fraction) + tr("", " left") }.joined(separator: " · ")
        }
    }

    /// 补充说明：余额的组成，或限额什么时候重置。没有可说的为空。
    func detail(now: Date = Date()) -> String? {
        var parts: [String] = []
        switch self {
        case .money(let items):
            if items.contains(where: { !$0.usable }) { parts.append(tr("余额不足，暂时不能调用", "Not enough balance to make calls")) }
            for item in items {
                if let cash = item.cash { parts.append(tr("充值 ", "Topped up ") + Money.label(cash, item.currency)) }
                if let granted = item.granted, Double(granted) != 0 { parts.append(tr("赠送 ", "Granted ") + Money.label(granted, item.currency)) }
            }
        case .quota(let items):
            for item in items {
                var text = "\(item.title) \(item.remaining) / \(item.limit)"
                if let resets = item.resets, resets > now { text += tr("，", ", ") + Self.countdown(resets.timeIntervalSince(now)) }
                parts.append(text)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 快用完了：余额不能再调用，或某个限额剩下不到一成。
    var isLow: Bool {
        switch self {
        case .money(let items): items.contains { !$0.usable }
        case .quota(let items): items.contains { $0.fraction < 0.1 }
        }
    }

    private static func countdown(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes >= 2 * 1_440 { return tr("\(minutes / 1_440) 天后重置", "resets in \(minutes / 1_440) d") }
        if minutes >= 60 { return tr("\(minutes / 60) 小时后重置", "resets in \(minutes / 60) h") }
        return tr("\(minutes) 分钟后重置", "resets in \(minutes) min")
    }

    // MARK: - 解析

    /// - Parameter baseURL: Kimi 开放平台据此判断币种。
    static func parse(_ data: Data, kind: ProviderPreset, baseURL: String) throws -> AccountBalance {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        switch kind {
        case .deepSeek: return try deepSeek(json)
        case .kimiPlatform: return try kimiPlatform(json, baseURL: baseURL)
        case .kimiCode: return try kimiCode(json)
        case .openRouter, .codex, .custom: throw Failure.unavailable
        }
    }

    private static func deepSeek(_ json: [String: Any]) throws -> AccountBalance {
        let usable = json["is_available"] as? Bool ?? true
        let items = (json["balance_infos"] as? [[String: Any]] ?? []).compactMap { info -> Money? in
            guard let total = amount(info["total_balance"]) else { return nil }
            return Money(currency: info["currency"] as? String, total: total, cash: amount(info["topped_up_balance"]),
                         granted: amount(info["granted_balance"]), usable: usable)
        }
        guard !items.isEmpty else { throw Failure.unreadable }
        return .money(items)
    }

    private static func kimiPlatform(_ json: [String: Any], baseURL: String) throws -> AccountBalance {
        guard let data = json["data"] as? [String: Any], let total = amount(data["available_balance"]) else { throw Failure.unreadable }
        // 文档：可用余额不大于 0 时不能调用
        return .money([Money(currency: kimiCurrency(baseURL), total: total, cash: amount(data["cash_balance"]),
                             granted: amount(data["voucher_balance"]), usable: (Double(total) ?? 0) > 0)])
    }

    /// 国内站（api.moonshot.cn）是人民币，国际站（api.moonshot.ai）是美元；代理等其他地址不猜。
    static func kimiCurrency(_ baseURL: String) -> String? {
        let host = URL(string: baseURL.contains("://") ? baseURL : "https://" + baseURL)?.host?.lowercased() ?? ""
        if host.hasSuffix("moonshot.cn") { return "CNY" }
        if host.hasSuffix("moonshot.ai") { return "USD" }
        return nil
    }

    private static func kimiCode(_ json: [String: Any]) throws -> AccountBalance {
        var items: [Quota] = []
        if let usage = json["usage"] as? [String: Any], let week = quota(usage, item: usage, window: [:]) { items.append(week) }
        for item in json["limits"] as? [[String: Any]] ?? [] {
            if let limit = quota(item["detail"] as? [String: Any] ?? item, item: item, window: item["window"] as? [String: Any] ?? [:]) {
                items.append(limit)
            }
        }
        guard !items.isEmpty else { throw Failure.unreadable }
        return .quota(items)
    }

    private static func quota(_ detail: [String: Any], item: [String: Any], window: [String: Any]) -> Quota? {
        guard let limit = integer(detail["limit"]), limit > 0 else { return nil }
        guard let remaining = integer(detail["remaining"]) ?? integer(detail["used"]).map({ limit - $0 }) else { return nil }
        func first(_ keys: [String], in sources: [[String: Any]]) -> Any? {
            for source in sources { for key in keys { if let value = source[key], !(value is NSNull) { return value } } }
            return nil
        }
        let name = first(["name", "title", "scope"], in: [item, detail]) as? String
        var minutes: Int?
        if let duration = integer(first(["duration"], in: [window, item, detail])), duration > 0 {
            let unit = (first(["timeUnit"], in: [window, item, detail]) as? String ?? "").uppercased()
            minutes = unit.contains("DAY") ? duration * 1_440 : unit.contains("HOUR") ? duration * 60
                : unit.contains("MINUTE") ? duration : max(1, duration / 60)
        }
        var resets = (first(["reset_at", "resetAt", "reset_time", "resetTime"], in: [detail]) as? String).flatMap(date)
        if resets == nil, let seconds = integer(first(["reset_in", "resetIn", "ttl"], in: [detail])), seconds > 0 {
            resets = Date(timeIntervalSinceNow: Double(seconds))
        }
        return Quota(name: name?.isEmpty == false ? name : nil, minutes: minutes, limit: limit,
                     remaining: min(max(remaining, 0), limit), resets: resets)
    }

    /// 金额：字符串（DeepSeek）原样用，数字（Kimi）保留两位小数。
    private static func amount(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return Double(trimmed) == nil ? nil : trimmed
        }
        return (value as? NSNumber).map { String(format: "%.2f", $0.doubleValue) }
    }

    /// 接口里的整数有时写成字符串。
    private static func integer(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        return (value as? NSNumber)?.intValue
    }

    /// ISO 8601，小数秒可能多到九位：去掉小数再读。
    private static func date(_ text: String) -> Date? {
        ISO8601DateFormatter().date(from: text.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression))
    }
}

/// 各服务商最近一次查到的额度，设置的「模型」页和 AI 面板的上下文弹窗共用。只在用户打开这两处、点刷新时查，不轮询。
@MainActor
@Observable
final class BalanceStore {
    enum State: Equatable {
        case loading
        case loaded(AccountBalance, at: Date)
        case failed(String)
    }

    private(set) var states: [UUID: State] = [:]
    /// 每个服务商正在进行的那次查询：换了 Key 或又查了一次时，旧的结果作废。
    @ObservationIgnored private var tokens: [UUID: UUID] = [:]

    /// 打开界面时用：一分钟内查到过就不再查。
    func refreshIfStale(_ config: ConnectionConfig, now: Date = Date()) {
        switch states[config.providerID] {
        case .loading: return
        case .loaded(_, let at) where now.timeIntervalSince(at) < 60: return
        default: refresh(config)
        }
    }

    func refresh(_ config: ConnectionConfig) {
        guard config.kind.hasBalance, !config.apiKey.isEmpty else { return }
        let id = config.providerID, token = UUID()
        tokens[id] = token
        states[id] = .loading
        Task {
            let state: State
            do {
                state = .loaded(try await ModelAPI.balance(config: config), at: Date())
            } catch {
                state = .failed(error.localizedDescription)
            }
            if tokens[id] == token { states[id] = state }
        }
    }

    /// 换了 Key、地址或接口类型：之前查到的不再作数。
    func clear(_ id: UUID) {
        tokens[id] = nil
        states[id] = nil
    }
}
