import AppKit

extension NSPasteboard {
    /// 把一段文字放进剪贴板，替换原有内容。
    static func copy(_ text: String) {
        general.clearContents()
        general.setString(text, forType: .string)
    }
}
