import AppKit
import Observation
import PDFKit

/// 当前课件上的批注：工具、颜色、选中和编辑状态、改动记录、撤销，以及写回原文件之后的收尾。
///
/// 批注直接加在界面上的 `PDFDocument` 里（PDFKit 负责显示），同时记进改动记录（`MarkupDraft`），
/// 每次改动后在后台存到数据目录，关掉应用也不丢。写回原文件、另存为见 `AppModel+Markup`。
@MainActor
@Observable
final class MarkupController {
    enum Tool: String, CaseIterable, Identifiable {
        case select, highlight, underline, strikeOut, note, text, ink

        var id: String { rawValue }
        /// 这个工具加的批注类型；「选择」没有。
        var kind: Markup.Kind? { Markup.Kind(rawValue: rawValue) }
        /// 点页面放一个（便签、文字框）或者拖动画线（画笔）：鼠标不再用来选文字。
        var placesOnPage: Bool { self == .note || self == .text || self == .ink }

        var title: String { kind?.title ?? tr("选择", "Select") }
        var symbol: String { kind?.symbol ?? "cursorarrow" }
    }

    /// 正在编辑的文字：便签、标注上的注释、文字框。`id` 为 nil 时是新建的，输入了文字才加到课件上。
    struct Editing: Equatable {
        enum Target: Equatable { case note, comment, text }

        var target: Target
        var id: String?
        var page: Int
        /// 页面坐标：便签图标、标注、文字框的位置。
        var rect: CGRect
        var text: String
        var color: String
        var fontSize: Double
    }

    /// 浮动元素在阅读区里的位置（左上角为原点），滚动、缩放时由 PDF 视图更新（`PDFReaderView`）。
    struct Layout: Equatable {
        /// 选中或正在编辑的批注；滚出可视区域时为 nil。
        var anchor: CGRect?
        /// 带注释的文字标注末尾的小气泡。
        var badges: [Badge] = []
    }

    struct Badge: Equatable, Identifiable {
        let id: String
        let point: CGPoint
        let text: String
    }

    let deck: URL
    let pdfURL: URL
    /// 只有 PDF 课件能写回原文件；PPT / Word 只能另存为 PDF。
    let canOverwrite: Bool

    var toolbarVisible: Bool {
        didSet {
            UserDefaults.standard.set(toolbarVisible, forKey: Keys.toolbar)
            if !toolbarVisible { tool = .select }
        }
    }
    var tool: Tool = .select {
        didSet {
            guard tool != oldValue else { return }
            endEditing()
            select(nil)
        }
    }
    private(set) var selectedID: String?
    var editing: Editing? {
        didSet { if editing?.id != oldValue?.id || editing?.rect != oldValue?.rect { onLayoutChange?() } }
    }
    var layout = Layout()
    /// 有还没写进原文件的改动。
    private(set) var hasUnsavedChanges = false
    private(set) var hasBackup = false
    /// 有批注的页（缩略图上做标记）。
    private(set) var pagesWithMarkup: Set<Int> = []
    var isSaving = false
    private(set) var colors: [Markup.Kind: MarkupColor] = [:]

    @ObservationIgnored let document: PDFDocument
    @ObservationIgnored private(set) var draft: MarkupDraft
    /// 原文件里的样子（按 id），用来判断改回原样就不算改动。
    @ObservationIgnored private var originals: [String: Markup] = [:]
    @ObservationIgnored private var items: [String: Markup] = [:]
    @ObservationIgnored private var annotations: [String: PDFAnnotation] = [:]
    @ObservationIgnored private var ids: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private let store: MarkupStore
    @ObservationIgnored private let backups: OriginalBackups
    /// 拖动开始时的样子。
    @ObservationIgnored private var moveOrigin: Markup?
    /// PDF 视图：撤销管理器、当前选中的文字、重绘。
    @ObservationIgnored weak var view: PDFView?
    /// 批注变了，让 PDF 视图重新算浮动元素的位置。
    @ObservationIgnored var onLayoutChange: (() -> Void)?
    /// 测试时换成自己的撤销管理器（PDF 视图不在窗口里时没有）。
    @ObservationIgnored var undoManagerOverride: UndoManager?
    private var undoManager: UndoManager? { undoManagerOverride ?? view?.undoManager }

    private enum Keys {
        static let toolbar = "markup.toolbar"
        static func color(_ kind: Markup.Kind) -> String { "markup.color.\(kind.rawValue)" }
    }

    nonisolated static let fontSizes: ClosedRange<Double> = 8...48
    nonisolated static let lineWidth: Double = 2

    init(document: PDFDocument, deck: URL, pdfURL: URL, canOverwrite: Bool,
         store: MarkupStore = .shared, backups: OriginalBackups = .shared) {
        self.document = document
        self.deck = deck.standardizedFileURL
        self.pdfURL = pdfURL
        self.canOverwrite = canOverwrite
        self.store = store
        self.backups = backups
        toolbarVisible = UserDefaults.standard.bool(forKey: Keys.toolbar)
        draft = store.load(for: deck)
        var colors: [Markup.Kind: MarkupColor] = [:]
        for kind in Markup.Kind.allCases {
            let stored = UserDefaults.standard.string(forKey: Keys.color(kind)).flatMap(MarkupColor.init(rawValue:))
            colors[kind] = stored.flatMap { MarkupColor.palette(for: kind).contains($0) ? $0 : nil } ?? MarkupColor.defaultColor(for: kind)
        }
        self.colors = colors
        let fileEntries = MarkupPDF.entries(in: document)
        for entry in fileEntries {
            originals[entry.id] = MarkupPDF.markup(from: entry.annotation, id: entry.id, page: entry.page)
        }
        index(draft.isEmpty ? fileEntries : MarkupPDF.apply(draft, to: document))
        hasBackup = canOverwrite && backups.backup(for: deck) != nil
        refresh()
    }

    private func index(_ entries: [MarkupPDF.Entry]) {
        items = [:]
        annotations = [:]
        ids = [:]
        for entry in entries {
            guard let markup = MarkupPDF.markup(from: entry.annotation, id: entry.id, page: entry.page) else { continue }
            items[entry.id] = markup
            annotations[entry.id] = entry.annotation
            ids[ObjectIdentifier(entry.annotation)] = entry.id
        }
    }

    /// 关闭课件：等改动写完，撤销栈里去掉这份课件的操作。
    func close() {
        endEditing()
        store.flush()
        undoManager?.removeAllActions(withTarget: self)
    }

    // MARK: - 查询

    func item(_ id: String) -> Markup? { items[id] }

    var selected: Markup? { selectedID.flatMap { items[$0] } }

    func items(onPage page: Int) -> [Markup] {
        items.values.filter { $0.page == page }
    }

    func color(for kind: Markup.Kind) -> MarkupColor {
        colors[kind] ?? MarkupColor.defaultColor(for: kind)
    }

    /// 工具条上选的颜色：以后新加的这类批注用它。
    func setColor(_ color: MarkupColor, for kind: Markup.Kind) {
        colors[kind] = color
        UserDefaults.standard.set(color.rawValue, forKey: Keys.color(kind))
    }

    /// 浮动元素对准的位置：正在编辑的，否则是选中的批注。
    var focus: (page: Int, rect: CGRect)? {
        if let editing { return (editing.page, editing.rect) }
        if let selected { return (selected.page, selected.bounds) }
        return nil
    }

    /// 文字标注下面的文字（「讲解」用）。每行稍微收窄一点，免得带上相邻行的字。
    func text(of id: String) -> String {
        guard let markup = items[id], markup.kind.isTextMarkup, let page = document.page(at: markup.page - 1) else { return "" }
        return (markup.lines ?? [markup.bounds])
            .compactMap { page.selection(for: $0.insetBy(dx: 0, dy: $0.height * 0.25))?.string }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// 点在页面上的哪条批注（取最上面的）。`tolerance` 是页面坐标里的容差，画笔的细线也点得中。
    func hit(page number: Int, at point: CGPoint, tolerance: CGFloat) -> String? {
        guard let page = document.page(at: number - 1) else { return nil }
        for annotation in page.annotations.reversed() {
            guard annotation.shouldDisplay, let id = ids[ObjectIdentifier(annotation)], let markup = items[id] else { continue }
            if Self.contains(markup, point, tolerance: tolerance) { return id }
        }
        return nil
    }

    nonisolated static func contains(_ markup: Markup, _ point: CGPoint, tolerance: CGFloat) -> Bool {
        switch markup.kind {
        case .highlight, .underline, .strikeOut:
            return (markup.lines ?? [markup.bounds]).contains { $0.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
        case .note, .text:
            return markup.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .ink:
            guard markup.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return false }
            let reach = CGFloat(markup.lineWidth ?? lineWidth) / 2 + tolerance
            for stroke in markup.strokes ?? [] {
                if stroke.count == 1, hypot(stroke[0].x - point.x, stroke[0].y - point.y) <= reach { return true }
                for (a, b) in zip(stroke, stroke.dropFirst()) where distance(from: point, to: a, b) <= reach { return true }
            }
            return false
        }
    }

    private nonisolated static func distance(from p: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: - 新建

    /// 给当前选中的文字加高亮、下划线或删除线：跨页时每页一条，每行一组矩形。
    func markSelection(_ kind: Markup.Kind) {
        guard kind.isTextMarkup, let view, let selection = view.currentSelection else { return }
        let hex = color(for: kind).hex(for: kind)
        let lines = selection.selectionsByLine()
        var created: [Markup] = []
        for page in selection.pages {
            let number = document.index(for: page) + 1
            let rects = lines.filter { $0.pages.first == page }.map { $0.bounds(for: page) }
            if let markup = Markup.textMarkup(kind, page: number, lines: rects, color: hex) { created.append(markup) }
        }
        guard !created.isEmpty else { return }
        endEditing()
        // 同一次事件里登记的撤销会合成一步
        for markup in created { commit(markup.id, to: markup, action: kind.title) }
        view.clearSelection()
    }

    /// 便签：点在哪里就放在哪里（图标中心对准鼠标），输入了文字才加上。
    func beginNote(page: Int, at point: CGPoint) {
        guard let bounds = document.page(at: page - 1)?.bounds(for: .cropBox) else { return }
        endEditing()
        select(nil)
        let size = MarkupPDF.noteSize
        let rect = Self.clamp(CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size), into: bounds)
        let kind = Markup.Kind.note
        editing = Editing(target: .note, id: nil, page: page, rect: rect, text: "", color: color(for: kind).hex(for: kind), fontSize: 0)
    }

    /// 文字框：点的位置是左上角。
    func beginText(page: Int, at point: CGPoint) {
        guard let bounds = document.page(at: page - 1)?.bounds(for: .cropBox) else { return }
        endEditing()
        select(nil)
        let size = MarkupPDF.defaultFontSize
        let rect = Self.textBounds(" ", fontSize: size, topLeft: point, page: bounds)
        let kind = Markup.Kind.text
        editing = Editing(target: .text, id: nil, page: page, rect: rect, text: "", color: color(for: kind).hex(for: kind), fontSize: size)
    }

    /// 画完一笔。
    func addInk(page: Int, points: [CGPoint]) {
        let kind = Markup.Kind.ink
        guard let markup = Markup.ink(page: page, strokes: [InkStroke.smooth(points)], color: color(for: kind).hex(for: kind),
                                      lineWidth: Self.lineWidth) else { return }
        commit(markup.id, to: markup, action: kind.title)
    }

    /// 文字框的大小：按文字排版，最宽到页面右边或 320 点，左上角不动。
    static func textBounds(_ text: String, fontSize: Double, topLeft: CGPoint, page: CGRect) -> CGRect {
        let font = MarkupPDF.textFont(size: fontSize)
        let maxWidth = max(60, min(320, page.maxX - topLeft.x - 8))
        let size = (text.isEmpty ? " " : text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
        // PDFKit 画文字框时四周留了一点空，宽高再多留一些，免得最后一个词被挤到下一行
        let width = ceil(size.width) + 10, height = ceil(size.height) + 6
        return CGRect(x: topLeft.x, y: topLeft.y - height, width: width, height: height)
    }

    // MARK: - 选中、编辑

    func select(_ id: String?) {
        guard selectedID != id else { return }
        selectedID = id
        onLayoutChange?()
    }

    /// 单击一条批注：便签直接打开编辑，其余选中。
    func activate(_ id: String) {
        guard let markup = items[id] else { return }
        if markup.kind == .note {
            beginEditing(id)
        } else {
            endEditing()
            select(id)
        }
    }

    /// 编辑便签、文字框的文字，或者标注上的注释。
    func beginEditing(_ id: String) {
        guard let markup = items[id], markup.kind != .ink else { return }
        if editing?.id == id { return }
        endEditing()
        selectedID = id
        let target: Editing.Target = markup.kind == .note ? .note : markup.kind == .text ? .text : .comment
        if target == .text { annotations[id]?.shouldDisplay = false }
        editing = Editing(target: target, id: id, page: markup.page, rect: markup.bounds, text: markup.text ?? "",
                          color: markup.color, fontSize: markup.fontSize ?? MarkupPDF.defaultFontSize)
    }

    /// 结束编辑，把文字存下来。便签和文字框没有文字时删掉；注释没有文字时去掉注释。
    func endEditing() {
        guard let editing else { return }
        self.editing = nil
        // 焦点还在编辑框里的话交还给阅读区，方向键可以接着翻页
        if let view, let window = view.window, window.firstResponder is NSTextView { window.makeFirstResponder(view) }
        if let id = editing.id { annotations[id]?.shouldDisplay = true }
        let trimmed = editing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let text: String? = trimmed.isEmpty ? nil : editing.text.trimmingCharacters(in: .newlines)
        switch editing.target {
        case .note:
            if let id = editing.id, var markup = items[id] {
                guard let text else { return delete(id) }
                markup.text = text
                markup.color = editing.color
                commit(id, to: markup, action: tr("编辑便签", "Edit Note"))
            } else if let text {
                let markup = Markup(kind: .note, page: editing.page, bounds: editing.rect, color: editing.color, text: text)
                commit(markup.id, to: markup, action: Markup.Kind.note.title)
            }
        case .comment:
            guard let id = editing.id, var markup = items[id] else { return }
            markup.text = text
            commit(id, to: markup, action: tr("注释", "Comment"))
        case .text:
            guard let bounds = document.page(at: editing.page - 1)?.bounds(for: .cropBox) else { return }
            let topLeft = CGPoint(x: editing.rect.minX, y: editing.rect.maxY)
            if let id = editing.id, var markup = items[id] {
                guard let text else { return delete(id) }
                markup.text = text
                markup.color = editing.color
                markup.bounds = Self.textBounds(text, fontSize: editing.fontSize, topLeft: topLeft, page: bounds)
                commit(id, to: markup, action: tr("编辑文字框", "Edit Text Box"))
            } else if let text {
                let markup = Markup(kind: .text, page: editing.page,
                                    bounds: Self.textBounds(text, fontSize: editing.fontSize, topLeft: topLeft, page: bounds),
                                    color: editing.color, text: text, fontSize: editing.fontSize)
                commit(markup.id, to: markup, action: Markup.Kind.text.title)
            }
        }
    }

    /// 编辑卡片上点了「删除」。
    func deleteEditing() {
        guard let editing else { return }
        self.editing = nil
        if let view, let window = view.window, window.firstResponder is NSTextView { window.makeFirstResponder(view) }
        if let id = editing.id {
            annotations[id]?.shouldDisplay = true
            if editing.target == .comment, var markup = items[id] {
                markup.text = nil
                commit(id, to: markup, action: tr("删除注释", "Delete Comment"))
            } else {
                delete(id)
            }
        }
    }

    func recolor(_ id: String, _ color: MarkupColor) {
        guard var markup = items[id] else { return }
        markup.color = color.hex(for: markup.kind)
        setColor(color, for: markup.kind)
        commit(id, to: markup, action: tr("更改颜色", "Change Color"))
    }

    /// 文字框字号加减，左上角不动。
    func changeFontSize(_ id: String, by delta: Double) {
        guard var markup = items[id], markup.kind == .text,
              let bounds = document.page(at: markup.page - 1)?.bounds(for: .cropBox) else { return }
        let size = min(max((markup.fontSize ?? MarkupPDF.defaultFontSize) + delta, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        guard size != markup.fontSize else { return }
        markup.fontSize = size
        markup.bounds = Self.textBounds(markup.text ?? "", fontSize: size, topLeft: CGPoint(x: markup.bounds.minX, y: markup.bounds.maxY), page: bounds)
        commit(id, to: markup, action: tr("更改字号", "Change Font Size"))
    }

    func delete(_ id: String) {
        guard let markup = items[id] else { return }
        commit(id, to: nil, action: tr("删除\(markup.kind.title)", "Delete \(markup.kind.title)"))
    }

    func deleteSelected() {
        guard let selectedID else { return }
        delete(selectedID)
    }

    /// Esc：先结束编辑，再取消选中，最后回到「选择」工具。返回有没有用掉这次按键。
    func handleEscape() -> Bool {
        if editing != nil {
            endEditing()
            return true
        }
        if selectedID != nil {
            select(nil)
            return true
        }
        if tool != .select {
            tool = .select
            return true
        }
        return false
    }

    // MARK: - 拖动

    func beginMove(_ id: String) {
        guard let markup = items[id], markup.kind.isMovable else { return }
        endEditing()
        // 换成新生成的注释对象再拖：课件里原有的注释，PDFKit 改位置时可能按默认样式重画
        place(id, markup)
        moveOrigin = markup
        select(id)
    }

    /// 拖动中：只改注释的位置，松开时再记改动。
    func previewMove(_ id: String, by offset: CGVector) {
        guard let origin = moveOrigin, let annotation = annotations[id], let page = annotation.page else { return }
        let delta = clampOffset(offset, for: origin)
        annotation.bounds = origin.bounds.offsetBy(dx: delta.dx, dy: delta.dy)
        view?.annotationsChanged(on: page)
        onLayoutChange?()
    }

    func endMove(_ id: String, by offset: CGVector) {
        guard let origin = moveOrigin else { return }
        moveOrigin = nil
        let delta = clampOffset(offset, for: origin)
        guard delta.dx != 0 || delta.dy != 0 else { return }
        commit(id, to: origin.moved(by: delta), action: tr("移动\(origin.kind.title)", "Move \(origin.kind.title)"))
    }

    /// 不拖出页面。
    private func clampOffset(_ offset: CGVector, for markup: Markup) -> CGVector {
        guard let page = document.page(at: markup.page - 1)?.bounds(for: .cropBox) else { return offset }
        let b = markup.bounds
        guard b.width <= page.width, b.height <= page.height else { return offset }
        return CGVector(dx: min(max(offset.dx, page.minX - b.minX), page.maxX - b.maxX),
                        dy: min(max(offset.dy, page.minY - b.minY), page.maxY - b.maxY))
    }

    private static func clamp(_ rect: CGRect, into page: CGRect) -> CGRect {
        CGRect(x: min(max(rect.minX, page.minX), page.maxX - rect.width),
               y: min(max(rect.minY, page.minY), page.maxY - rect.height), width: rect.width, height: rect.height)
    }

    // MARK: - 改动

    /// 改一条批注（nil 表示删掉）：换掉文档上的注释、记进改动记录、在后台保存、登记撤销。
    /// 撤销时用旧的样子再走一遍这里，撤销管理器就自动登记了重做。
    private func commit(_ id: String, to new: Markup?, action: String) {
        let old = items[id]
        guard old != new else { return }
        place(id, new)
        draft.record(id: id, new, original: originals[id])
        store.save(draft)
        if let undo = undoManager {
            undo.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { target.commit(id, to: old, action: action) }
            }
            undo.setActionName(action)
        }
        if new == nil, selectedID == id { selectedID = nil }
        refresh()
    }

    /// 文档上换成新的样子（nil 表示去掉）。
    private func place(_ id: String, _ markup: Markup?) {
        if let old = annotations.removeValue(forKey: id) {
            ids[ObjectIdentifier(old)] = nil
            MarkupPDF.remove(old)
        }
        items[id] = nil
        guard let markup, let page = document.page(at: markup.page - 1) else { return }
        let annotation = MarkupPDF.annotation(for: markup)
        page.addAnnotation(annotation)
        annotations[id] = annotation
        ids[ObjectIdentifier(annotation)] = id
        items[id] = markup
    }

    private func refresh() {
        hasUnsavedChanges = !draft.isEmpty
        let pages = Set(items.values.map(\.page))
        if pages != pagesWithMarkup { pagesWithMarkup = pages }
        onLayoutChange?()
    }

    // MARK: - 写回原文件之后

    /// 改动已经写进原文件：原文件的样子跟着更新，改动记录只留下写入之后又改的部分。
    func didWrite(_ written: MarkupDraft) {
        for (id, markup) in written.changes { originals[id] = markup }
        for id in written.deleted { originals[id] = nil }
        var rebuilt = MarkupDraft(deckPath: draft.deckPath)
        for (id, markup) in items where originals[id] != markup { rebuilt.changes[id] = markup }
        for id in originals.keys where items[id] == nil { rebuilt.deleted.insert(id) }
        draft = rebuilt
        store.save(draft)
        hasBackup = backups.backup(for: deck) != nil
        refresh()
    }
}
