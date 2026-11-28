import Foundation

/// 粗略估算 token 数（没有各家的分词器）：中日韩文字约 0.6 个 token，其余字符约 0.3 个；
/// 一张页面截图按 2000 个计。只用于控制上下文不超出模型窗口，上限比例本身也留了余量。
enum TokenEstimate {
    static let image = 2_000

    static func of(_ text: String) -> Int {
        var wide = 0
        var narrow = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F: wide += 1
            default: narrow += 1
            }
        }
        return (wide * 6 + narrow * 3 + 9) / 10
    }

    /// 例如 860、128K、1M。
    static func label(_ tokens: Int) -> String {
        if tokens < 1_000 { return "\(max(tokens, 0))" }
        if tokens >= 1_000_000 {
            let value = Double(tokens) / 1_000_000
            return (value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)) + "M"
        }
        let k = tokens % 1024 == 0 ? tokens / 1024 : Int((Double(tokens) / 1000).rounded())
        return "\(k)K"
    }
}
