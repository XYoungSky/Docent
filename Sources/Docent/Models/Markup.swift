import AppKit
import Foundation

/// 用户加在课件上的一条批注：高亮、下划线、删除线、便签、文字框、画笔。
///
/// 坐标都是页面坐标（PDF 点，原点在左下，不含页面旋转），和 PDFKit 的页面坐标一致。
/// 存进改动记录（`MarkupDraft`），字段名定下后不再改。
struct Markup: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case highlight, underline, strikeOut, note, text, ink

        /// 作用在选中文字上的三种。
        var isTextMarkup: Bool { self == .highlight || self == .underline || self == .strikeOut }
        /// 便签、文字框、画笔可以拖动；文字标注跟着文字走，不能拖。
        var isMovable: Bool { !isTextMarkup }

        var title: String {
            switch self {
            case .highlight: tr("高亮", "Highlight")
            case .underline: tr("下划线", "Underline")
            case .strikeOut: tr("删除线", "Strikethrough")
            case .note: tr("便签", "Note")
            case .text: tr("文字框", "Text Box")
            case .ink: tr("画笔", "Pen")
            }
        }

        var symbol: String {
            switch self {
            case .highlight: "highlighter"
            case .underline: "underline"
            case .strikeOut: "strikethrough"
            case .note: "note.text"
            case .text: "character.textbox"
            case .ink: "scribble"
            }
        }
    }

    var id: String
    var kind: Kind
    /// 页码，从 1 开始（和 `PageRegion` 一致）。
    var page: Int
    var bounds: CGRect
    /// 文字标注每一行的矩形。
    var lines: [CGRect]?
    /// 画笔每一笔经过的点。
    var strokes: [[CGPoint]]?
    /// 颜色，`#RRGGBB`。
    var color: String
    /// 文字：标注上的注释、便签的内容、文字框里的字。
    var text: String?
    /// 画笔的粗细（点）。
    var lineWidth: Double?
    /// 文字框的字号（点）。
    var fontSize: Double?

    init(id: String = UUID().uuidString, kind: Kind, page: Int, bounds: CGRect, lines: [CGRect]? = nil,
         strokes: [[CGPoint]]? = nil, color: String, text: String? = nil, lineWidth: Double? = nil, fontSize: Double? = nil) {
        self.id = id
        self.kind = kind
        self.page = page
        self.bounds = bounds
        self.lines = lines
        self.strokes = strokes
        self.color = color
        self.text = text
        self.lineWidth = lineWidth
        self.fontSize = fontSize
    }

    /// 有没有注释文字（去掉空白后）。
    var hasText: Bool { !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// 整体平移（拖动便签、文字框、画笔）。
    func moved(by offset: CGVector) -> Markup {
        var copy = self
        copy.bounds = bounds.offsetBy(dx: offset.dx, dy: offset.dy)
        copy.lines = lines?.map { $0.offsetBy(dx: offset.dx, dy: offset.dy) }
        copy.strokes = strokes?.map { $0.map { CGPoint(x: $0.x + offset.dx, y: $0.y + offset.dy) } }
        return copy
    }

    /// 文字标注：由选中文字的每一行生成。没有有效的行时返回 nil。
    static func textMarkup(_ kind: Kind, page: Int, lines: [CGRect], color: String) -> Markup? {
        let lines = lines.filter { !$0.isNull && $0.width > 0.5 && $0.height > 0.5 }
        guard kind.isTextMarkup, let first = lines.first else { return nil }
        let bounds = lines.dropFirst().reduce(first) { $0.union($1) }
        return Markup(kind: kind, page: page, bounds: bounds, lines: lines, color: color)
    }

    /// 画笔：由几笔的点生成，框比线条外扩半个线宽。
    static func ink(page: Int, strokes: [[CGPoint]], color: String, lineWidth: Double) -> Markup? {
        let points = strokes.flatMap { $0 }
        guard let first = points.first else { return nil }
        var box = CGRect(origin: first, size: .zero)
        for point in points.dropFirst() { box = box.union(CGRect(origin: point, size: .zero)) }
        let pad = lineWidth / 2 + 1
        return Markup(kind: .ink, page: page, bounds: box.insetBy(dx: -pad, dy: -pad), strokes: strokes,
                      color: color, lineWidth: lineWidth)
    }
}

/// 批注工具条上的几种颜色。高亮和便签用浅色，线条和文字用同一色相的深色。
enum MarkupColor: String, CaseIterable, Identifiable, Sendable {
    case yellow, green, blue, pink, red, black

    var id: String { rawValue }

    /// 高亮、便签用的浅色。
    var light: String {
        switch self {
        case .yellow: "#F9D65C"
        case .green: "#A6DB8C"
        case .blue: "#9CCBF5"
        case .pink: "#F5A9C8"
        case .red: "#F5A49A"
        case .black: "#C9C6BD"
        }
    }

    /// 下划线、删除线、文字框、画笔用的深色。
    var strong: String {
        switch self {
        case .yellow: "#D9A400"
        case .green: "#3E9B4F"
        case .blue: "#2F6FD6"
        case .pink: "#D6457E"
        case .red: "#D9432F"
        case .black: "#1F1E1D"
        }
    }

    func hex(for kind: Markup.Kind) -> String {
        Self.usesLight(kind) ? light : strong
    }

    var title: String {
        switch self {
        case .yellow: tr("黄色", "Yellow")
        case .green: tr("绿色", "Green")
        case .blue: tr("蓝色", "Blue")
        case .pink: tr("粉色", "Pink")
        case .red: tr("红色", "Red")
        case .black: tr("黑色", "Black")
        }
    }

    private static func usesLight(_ kind: Markup.Kind) -> Bool { kind == .highlight || kind == .note }

    /// 这种批注可选的颜色：高亮和便签不给黑色。
    static func palette(for kind: Markup.Kind) -> [MarkupColor] {
        usesLight(kind) ? allCases.filter { $0 != .black } : allCases
    }

    /// 新建批注的默认颜色。
    static func defaultColor(for kind: Markup.Kind) -> MarkupColor {
        switch kind {
        case .highlight, .note: .yellow
        case .underline, .strikeOut, .ink: .red
        case .text: .black
        }
    }

    /// 某个颜色值对应工具条上的哪一个（课件里原有的批注颜色可能不在其中）。
    static func matching(_ hex: String, for kind: Markup.Kind) -> MarkupColor? {
        palette(for: kind).first { $0.hex(for: kind).caseInsensitiveCompare(hex) == .orderedSame }
    }
}

/// 一份课件的批注相对原文件的改动：新增或改过的批注（按 id），以及删掉的、原文件里有的批注。
///
/// 打开课件时套到文件原有的批注上（`MarkupPDF.apply`）；写回原文件之后清空。
/// 只记改动、不记整份列表：文件在别处加过批注（比如「预览」）时，那些批注不会被这里的记录盖掉。
struct MarkupDraft: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = MarkupDraft.currentVersion
    var deckPath: String
    var changes: [String: Markup] = [:]
    var deleted: Set<String> = []

    init(deckPath: String) {
        self.deckPath = deckPath
    }

    var isEmpty: Bool { changes.isEmpty && deleted.isEmpty }

    /// 记一次改动。
    /// - Parameters:
    ///   - markup: 改成什么样；nil 表示删掉。
    ///   - original: 原文件里这条批注的样子；不在原文件里时为 nil。改回原样就不算改动。
    mutating func record(id: String, _ markup: Markup?, original: Markup?) {
        guard let markup else {
            changes[id] = nil
            if original != nil { deleted.insert(id) }
            return
        }
        deleted.remove(id)
        changes[id] = markup == original ? nil : markup
    }

    /// 套到原文件上要做什么：先从页面上去掉 `remove` 里的批注（删掉的、要换成新样子的），再加上 `add`。
    /// 原文件里已经没有的 id，删除就忽略，改动就当作新增（文件在别处被改过时）。
    func plan(fileIDs: some Sequence<String>) -> (remove: Set<String>, add: [Markup]) {
        let existing = Set(fileIDs)
        let remove = deleted.union(changes.keys).intersection(existing)
        let add = changes.values.sorted { ($0.page, $0.id) < ($1.page, $1.id) }
        return (remove, add)
    }
}

// MARK: - 颜色

extension NSColor {
    /// `#RRGGBB` → 颜色；格式不对时为 nil。
    convenience init?(markupHex hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(hex: value)
    }

    /// 颜色 → `#RRGGBB`（按 sRGB，忽略透明度）。
    var markupHex: String {
        let color = usingColorSpace(.sRGB) ?? self
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
    }
}

// MARK: - 画笔的线条

enum InkStroke {
    /// 鼠标采样之间可能隔得很远：先去掉挨得太近的点，再用 Catmull-Rom 曲线补点，
    /// 存成相邻点不超过 `spacing` 的折线。存折线而不是曲线，写进 PDF 再读回来不会走样。
    static func smooth(_ points: [CGPoint], minDistance: CGFloat = 0.75, spacing: CGFloat = 1.5) -> [CGPoint] {
        var kept: [CGPoint] = []
        for point in points {
            if let last = kept.last, hypot(point.x - last.x, point.y - last.y) < minDistance { continue }
            kept.append(point)
        }
        guard kept.count > 2 else { return kept }
        var result: [CGPoint] = [kept[0]]
        for index in 0..<(kept.count - 1) {
            let p0 = kept[max(index - 1, 0)], p1 = kept[index], p2 = kept[index + 1], p3 = kept[min(index + 2, kept.count - 1)]
            let steps = max(1, Int((hypot(p2.x - p1.x, p2.y - p1.y) / spacing).rounded(.up)))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                result.append(catmullRom(p0, p1, p2, p3, t))
            }
        }
        return result
    }

    private static func catmullRom(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
        let t2 = t * t, t3 = t2 * t
        func axis(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
            0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
        }
        return CGPoint(x: axis(p0.x, p1.x, p2.x, p3.x), y: axis(p0.y, p1.y, p2.y, p3.y))
    }
}
