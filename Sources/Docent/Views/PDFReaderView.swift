import PDFKit
import SwiftUI

// 阅读区里的 PDFView：SwiftUI 封装，以及处理框选、批注、右键菜单和 Esc 的 PDFView 子类。

struct PDFReaderView: NSViewRepresentable {
    let reader: ReaderModel
    let dragSelectsRegion: Bool
    let contextItems: (String?) -> [PopMenuItem]
    /// 右键点在批注上时的菜单。
    let markupItems: (String) -> [PopMenuItem]

    func makeCoordinator() -> Coordinator { Coordinator(reader: reader) }

    func makeNSView(context: Context) -> ReaderPDFView {
        let view = ReaderPDFView()
        view.document = reader.document
        view.displayMode = reader.continuousScroll ? .singlePageContinuous : .singlePage
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        view.autoScales = true
        view.backgroundColor = Theme.canvasNSColor
        view.wantsLayer = true
        view.contextItems = contextItems
        view.markupItems = markupItems
        view.dragSelectsRegion = dragSelectsRegion
        view.markup = reader.markup
        reader.markup.view = view
        reader.finder.view = view
        view.finder = reader.finder
        reader.pdf.view = view

        if reader.currentPage > 1 {
            view.pendingPage = reader.document.page(at: reader.currentPage - 1)
        }
        context.coordinator.observe(view)
        return view
    }

    func updateNSView(_ view: ReaderPDFView, context: Context) {
        view.contextItems = contextItems
        view.markupItems = markupItems
        view.dragSelectsRegion = dragSelectsRegion
    }

    static func dismantleNSView(_ view: ReaderPDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    @MainActor
    final class Coordinator {
        private let reader: ReaderModel
        private var observers: [NSObjectProtocol] = []
        private weak var view: ReaderPDFView?

        init(reader: ReaderModel) { self.reader = reader }

        func observe(_ view: ReaderPDFView) {
            self.view = view
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let view, let page = view.currentPage, let document = view.document else { return }
                    self?.reader.pageDidChange(to: document.index(for: page) + 1)
                    self?.updateMarkupLayout()
                }
            })
            // 点课件上的录音批注：打开「课堂录音」，跳到那一条录音的那个时间
            observers.append(center.addObserver(forName: .PDFViewAnnotationHit, object: view, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard let annotation = note.userInfo?["PDFAnnotationHit"] as? PDFAnnotation,
                          let target = LectureAnnotations.target(of: annotation) else { return }
                    RecordingsWindow.shared.show(select: target.recording, at: target.time)
                }
            })
            observers.append(center.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let text = view?.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if self.reader.selection != text { self.reader.selection = text }
                    if text.isEmpty { self.reader.selectionBarVisible = false }
                }
            })
            observers.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let view, let reader = self?.reader else { return }
                    let scale = Double(view.scaleFactor)
                    if abs(reader.scale - scale) > 0.001 { reader.scale = scale }
                    self?.updateSelectionRect()
                    self?.updateRegionRect()
                    self?.updateMarkupLayout()
                }
            })
            // 滚动时让工具条跟随选中文字
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updateSelectionRect()
                        self?.updateRegionRect()
                        self?.updateMarkupLayout()
                    }
                })
            }
            reader.markup.onLayoutChange = { [weak self] in self?.updateMarkupLayout() }
            view.onMouseDown = { [weak self] in
                self?.reader.selectionBarVisible = false
                // 点到别处就取消框选，和选中文字一样
                if self?.reader.region != nil || self?.reader.regionRect != nil { self?.reader.clearRegion() }
            }
            view.onMouseUp = { [weak self] in
                guard let self else { return }
                self.updateSelectionRect()
                self.reader.selectionBarVisible = !self.reader.selection.isEmpty && self.reader.selectionRect != nil
            }
            view.onRegionChanged = { [weak self, weak view] rect in
                guard let self, let view else { return }
                self.reader.regionRect = Self.flipped(rect, in: view)
            }
            view.onRegionFinished = { [weak self, weak view] page, rect in
                guard let self, let view else { return }
                self.finishRegion(page: page, rect: rect, in: view)
            }
            view.onCancel = { [weak self] in
                guard let self else { return }
                if self.reader.region != nil || self.reader.regionRect != nil { self.reader.clearRegion() }
                self.reader.selectionBarVisible = false
                self.view?.clearSelection()
            }
        }

        private func finishRegion(page: PDFPage, rect: CGRect?, in view: ReaderPDFView) {
            guard let rect, let document = view.document else {
                reader.clearRegion()
                return
            }
            let pageRect = view.convert(page.bounds(for: view.displayBox), from: page)
            guard let region = PageRegion.normalized(page: document.index(for: page) + 1, rect: rect, in: pageRect) else {
                reader.clearRegion()
                return
            }
            let text = page.selection(for: view.convert(rect, to: page))?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            reader.setRegion(region, text: text)
            updateRegionRect()
        }

        /// 滚动、缩放后让框跟着页面走。
        private func updateRegionRect() {
            guard let view, let region = reader.region, let page = view.document?.page(at: region.page - 1) else { return }
            let pageRect = view.convert(page.bounds(for: view.displayBox), from: page)
            let flipped = Self.flipped(region.rect(in: pageRect), in: view)
            reader.regionRect = flipped.intersects(view.bounds) ? flipped : nil
        }

        /// 批注的浮动元素（选中框、工具条、编辑卡片、注释气泡）跟着页面走。
        private func updateMarkupLayout() {
            guard let view, let document = view.document else { return }
            let markup = reader.markup
            var layout = MarkupController.Layout()
            if let focus = markup.focus, let page = document.page(at: focus.page - 1) {
                let rect = Self.flipped(view.convert(focus.rect, from: page), in: view)
                layout.anchor = rect.intersects(view.bounds) ? rect : nil
            }
            for page in view.visiblePages {
                let number = document.index(for: page) + 1
                for item in markup.items(onPage: number) where item.kind.isTextMarkup && item.hasText {
                    let last = item.lines?.last ?? item.bounds
                    let corner = view.convert(CGPoint(x: last.maxX, y: last.maxY), from: page)
                    let point = CGPoint(x: corner.x, y: view.bounds.height - corner.y)
                    if view.bounds.insetBy(dx: 4, dy: 4).contains(point) {
                        layout.badges.append(.init(id: item.id, point: point, text: item.text ?? ""))
                    }
                }
            }
            layout.badges.sort { $0.id < $1.id }
            if markup.layout != layout { markup.layout = layout }
        }

        /// PDFView 的坐标 y 轴向上；SwiftUI 叠加层的原点在左上角。
        private static func flipped(_ rect: CGRect, in view: NSView) -> CGRect {
            CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }

        private func updateSelectionRect() {
            guard let view, let selection = view.currentSelection, let page = selection.pages.first,
                  !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                reader.selectionRect = nil
                return
            }
            let rect = view.convert(selection.bounds(for: page), from: page)
            let flipped = CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height)
            // 选中内容滚出可视区域时隐藏工具条
            reader.selectionRect = flipped.intersects(view.bounds) ? flipped : nil
        }

        func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            reader.markup.onLayoutChange = nil
        }
    }
}

/// 用自绘菜单替换系统右键菜单，把鼠标按下/松开告知选中工具条，并处理框选和批注。
final class ReaderPDFView: PDFView {
    var contextItems: ((String?) -> [PopMenuItem])?
    var markupItems: ((String) -> [PopMenuItem])?
    var onMouseDown: (() -> Void)?
    var onMouseUp: (() -> Void)?
    /// 拖动默认是框选（设置里切换）；按住 Shift 临时换成另一种。
    var dragSelectsRegion = false
    /// 框选拖动中：框在视图中的位置（y 轴向上）。
    var onRegionChanged: ((CGRect) -> Void)?
    /// 框选结束：所在页和框（视图坐标，已裁到页面内）；框太小时为 nil。
    var onRegionFinished: ((PDFPage, CGRect?) -> Void)?
    /// Esc。
    var onCancel: (() -> Void)?
    /// Esc 没有别的可取消时关掉搜索条。
    weak var finder: DocumentFinder?
    /// 恢复上次阅读位置：等视图有了实际尺寸再跳转，否则自动缩放会把位置重置回第一页。
    var pendingPage: PDFPage?
    weak var markup: MarkupController?
    /// 这次按下鼠标的位置：松开时据此判断是点按还是拖选。
    private var downPoint: CGPoint?
    private lazy var inkPreview: InkPreviewView = {
        let preview = InkPreviewView(frame: bounds)
        preview.autoresizingMask = [.width, .height]
        addSubview(preview)
        return preview
    }()

    /// 打开课件时由阅读区获得焦点：方向键可直接翻页，搜索框也不会在启动时被聚焦。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func layout() {
        super.layout()
        guard let page = pendingPage, bounds.width > 0, bounds.height > 0, window != nil else { return }
        pendingPage = nil
        DispatchQueue.main.async { [weak self] in self?.go(to: page) }
    }

    private var tool: MarkupController.Tool { markup?.tool ?? .select }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        let point = convert(event.locationInWindow, from: nil)
        downPoint = point
        if let markup, let window, handleMarkup(event, at: point, markup: markup, in: window) { return }
        if tool == .select, wantsRegion(event.modifierFlags), let window, trackRegion(from: event, in: window) { return }
        super.mouseDown(with: event)
        // PDFView 可能在 mouseDown 内部跟踪拖选：返回时鼠标若已松开，就在这里收尾
        if NSApp.currentEvent?.type == .leftMouseUp { finishClick(NSApp.currentEvent) }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishClick(event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    // MARK: 批注

    /// 页面上的点（页面坐标）和页码；点在页面之外时为 nil。
    private func pagePoint(_ point: CGPoint) -> (page: PDFPage, number: Int, point: CGPoint)? {
        guard let page = page(for: point, nearest: false), let document else { return nil }
        return (page, document.index(for: page) + 1, convert(point, to: page))
    }

    /// 页面坐标里的点击容差：屏幕上约 4 点。
    private var tolerance: CGFloat { 4 / max(scaleFactor, 0.01) }

    /// 按工具处理按下鼠标。返回 true 表示已经处理完，不再交给 PDFView。
    private func handleMarkup(_ event: NSEvent, at point: CGPoint, markup: MarkupController, in window: NSWindow) -> Bool {
        markup.endEditing()
        guard let target = pagePoint(point) else {
            markup.select(nil)
            return markup.tool.placesOnPage
        }
        if markup.tool == .ink {
            markup.select(nil)
            trackInk(from: event, on: target.page, number: target.number, in: window)
            return true
        }
        if let id = markup.hit(page: target.number, at: target.point, tolerance: tolerance),
           let item = markup.item(id), item.kind.isMovable {
            trackMove(id, kind: item.kind, from: event, on: target.page, in: window)
            return true
        }
        markup.select(nil)
        if markup.tool == .note || markup.tool == .text {
            // 点按放一个；拖动不算
            if waitForClick(from: event, in: window) {
                if markup.tool == .note {
                    markup.beginNote(page: target.number, at: target.point)
                } else {
                    markup.beginText(page: target.number, at: target.point)
                }
            }
            return true
        }
        return false
    }

    /// 松开鼠标：高亮类工具把拖选的文字标上；点按（没有拖选）文字标注时选中它。
    private func finishClick(_ event: NSEvent?) {
        onMouseUp?()
        guard let markup else { return }
        let selected = !(currentSelection?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let kind = markup.tool.kind, kind.isTextMarkup, selected {
            markup.markSelection(kind)
            return
        }
        guard !selected, let down = downPoint, let event else { return }
        let up = convert(event.locationInWindow, from: nil)
        guard hypot(up.x - down.x, up.y - down.y) < 3, let target = pagePoint(up),
              let id = markup.hit(page: target.number, at: target.point, tolerance: tolerance) else { return }
        if event.clickCount >= 2 { markup.beginEditing(id) } else { markup.activate(id) }
    }

    /// 拖动便签、文字框、画笔；只是点按时选中（便签打开编辑），双击文字框编辑文字。
    private func trackMove(_ id: String, kind: Markup.Kind, from down: NSEvent, on page: PDFPage, in window: NSWindow) {
        guard let markup else { return }
        if down.clickCount >= 2 {
            markup.beginEditing(id)
            return
        }
        let anchor = convert(convert(down.locationInWindow, from: nil), to: page)
        var dragging = false
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let current = convert(convert(event.locationInWindow, from: nil), to: page)
            let offset = CGVector(dx: current.x - anchor.x, dy: current.y - anchor.y)
            if event.type == .leftMouseUp {
                if dragging {
                    markup.endMove(id, by: offset)
                    NSCursor.openHand.set()
                } else {
                    markup.activate(id)
                }
                return
            }
            if !dragging {
                guard hypot(offset.dx, offset.dy) * scaleFactor >= 3 else { continue }
                dragging = true
                markup.beginMove(id)
                NSCursor.closedHand.set()
            }
            documentView?.autoscroll(with: event)
            markup.previewMove(id, by: offset)
        }
    }

    /// 画一笔：点记在页面坐标里（拖到边缘自动滚动时视图坐标会变），预览每次重新换算到视图上。
    private func trackInk(from down: NSEvent, on page: PDFPage, number: Int, in window: NSWindow) {
        guard let markup else { return }
        let box = page.bounds(for: displayBox)
        func point(_ event: NSEvent) -> CGPoint {
            let p = convert(convert(event.locationInWindow, from: nil), to: page)
            return CGPoint(x: min(max(p.x, box.minX), box.maxX), y: min(max(p.y, box.minY), box.maxY))
        }
        var points = [point(down)]
        let preview = inkPreview
        let kind = Markup.Kind.ink
        preview.color = NSColor(markupHex: markup.color(for: kind).hex(for: kind)) ?? .systemRed
        preview.width = CGFloat(MarkupController.lineWidth) * scaleFactor
        preview.points = points.map { convert($0, from: page) }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if event.type == .leftMouseUp { break }
            documentView?.autoscroll(with: event)
            points.append(point(event))
            preview.points = points.map { convert($0, from: page) }
        }
        preview.points = []
        markup.addInk(page: number, points: points)
    }

    /// 等鼠标松开：没怎么动就是点按。
    private func waitForClick(from down: NSEvent, in window: NSWindow) -> Bool {
        let start = down.locationInWindow
        var moved = false
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 { moved = true }
            if event.type == .leftMouseUp { return !moved }
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad])
        if let markup, markup.selectedID != nil, markup.editing == nil, flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 {
            markup.deleteSelected()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: 框选

    private func wantsRegion(_ flags: NSEvent.ModifierFlags) -> Bool {
        dragSelectsRegion != flags.contains(.shift)
    }

    /// 跟踪一次框选拖动。没有拖动（只是点按）时返回 false：把松开事件放回队列，交给 PDFView 照常处理
    /// （点链接、取消选中、Shift + 点按扩展选区）。
    private func trackRegion(from down: NSEvent, in window: NSWindow) -> Bool {
        let start = convert(down.locationInWindow, from: nil)
        guard let page = page(for: start, nearest: false) else { return false }
        // 起点记在页面坐标里：拖到边缘自动滚动时，视图坐标会变
        let anchor = convert(start, to: page)
        var dragging = false
        var current = start
        func box() -> (CGRect, CGRect) {
            let origin = convert(anchor, from: page)
            let pageRect = convert(page.bounds(for: displayBox), from: page)
            let rect = CGRect(x: min(origin.x, current.x), y: min(origin.y, current.y),
                              width: abs(current.x - origin.x), height: abs(current.y - origin.y))
            return (rect.intersection(pageRect), pageRect)
        }
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            current = convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseUp {
                guard dragging else {
                    window.postEvent(event, atStart: true)
                    return false
                }
                let (rect, _) = box()
                let valid = !rect.isNull && rect.width >= PageRegion.minimumSide && rect.height >= PageRegion.minimumSide
                onRegionFinished?(page, valid ? rect : nil)
                return true
            }
            if !dragging {
                guard hypot(current.x - start.x, current.y - start.y) >= 4 else { continue }
                dragging = true
                clearSelection()
            }
            documentView?.autoscroll(with: event)
            let (rect, _) = box()
            if !rect.isNull { onRegionChanged?(rect) }
        }
        return true
    }

    // MARK: 光标

    override func mouseMoved(with event: NSEvent) {
        if updateCursor(event.modifierFlags, at: convert(event.locationInWindow, from: nil)) { return }
        super.mouseMoved(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        // 只在刚才显示的是自己设的光标时换回来，按 ⌘ 等其他修饰键不影响 PDFView 自己的光标
        let wasCustom = showsCustomCursor
        if !updateCursor(event.modifierFlags, at: point), wasCustom { NSCursor.arrow.set() }
    }

    private var showsCustomCursor = false

    /// 能拖动的批注上显示手形；画笔、便签、文字框工具在页面上显示十字；框选模式下显示十字。
    private func updateCursor(_ flags: NSEvent.ModifierFlags, at point: CGPoint) -> Bool {
        showsCustomCursor = false
        guard let target = pagePoint(point) else { return false }
        if let markup {
            if markup.tool != .ink, let id = markup.hit(page: target.number, at: target.point, tolerance: tolerance),
               markup.item(id)?.kind.isMovable == true {
                NSCursor.openHand.set()
                showsCustomCursor = true
                return true
            }
            if markup.tool.placesOnPage {
                NSCursor.crosshair.set()
                showsCustomCursor = true
                return true
            }
        }
        guard tool == .select, wantsRegion(flags) else { return false }
        NSCursor.crosshair.set()
        showsCustomCursor = true
        return true
    }

    // MARK: 键盘、右键

    override func cancelOperation(_ sender: Any?) {
        let hadSelection = currentSelection != nil
        onCancel?()
        guard !hadSelection, markup?.handleEscape() != true else { return }
        if let finder, finder.isVisible { finder.close() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let window, let contextItems else { return }
        onMouseDown?()
        let point = convert(event.locationInWindow, from: nil)
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        if let markup, let markupItems, let target = pagePoint(point),
           let id = markup.hit(page: target.number, at: target.point, tolerance: tolerance) {
            markup.endEditing()
            markup.select(id)
            PopMenu.shared.show(markupItems(id), placement: .at(screen), in: window)
            return
        }
        let text = currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = contextItems(text?.isEmpty == false ? text : nil)
        PopMenu.shared.show(items, placement: .at(screen), in: window)
    }
}

/// 画笔拖动时的实时预览，盖在 PDFView 上，不接收鼠标。
private final class InkPreviewView: NSView {
    var color: NSColor = .systemRed
    var width: CGFloat = 2
    var points: [CGPoint] = [] {
        didSet { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let first = points.first else { return }
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: first)
        for point in points.dropFirst() { path.line(to: point) }
        if points.count == 1 { path.line(to: CGPoint(x: first.x + 0.1, y: first.y)) }
        color.setStroke()
        path.stroke()
    }
}
