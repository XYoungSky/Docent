import PDFKit
import SwiftUI

// 阅读区里的 PDFView：SwiftUI 封装，以及处理框选、右键菜单和 Esc 的 PDFView 子类。

struct PDFReaderView: NSViewRepresentable {
    let reader: ReaderModel
    let dragSelectsRegion: Bool
    let contextItems: (String?) -> [PopMenuItem]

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
        view.dragSelectsRegion = dragSelectsRegion
        reader.pdf.view = view

        if reader.currentPage > 1 {
            view.pendingPage = reader.document.page(at: reader.currentPage - 1)
        }
        context.coordinator.observe(view)
        return view
    }

    func updateNSView(_ view: ReaderPDFView, context: Context) {
        view.contextItems = contextItems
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
                }
            })
            // 滚动时让工具条跟随选中文字
            if let clip = view.documentView?.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updateSelectionRect()
                        self?.updateRegionRect()
                    }
                })
            }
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
        }
    }
}

/// 用自绘菜单替换系统右键菜单，把鼠标按下/松开告知选中工具条，并处理框选。
final class ReaderPDFView: PDFView {
    var contextItems: ((String?) -> [PopMenuItem])?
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
    /// 恢复上次阅读位置：等视图有了实际尺寸再跳转，否则自动缩放会把位置重置回第一页。
    var pendingPage: PDFPage?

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

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        if wantsRegion(event.modifierFlags), let window, trackRegion(from: event, in: window) { return }
        super.mouseDown(with: event)
        // PDFView 可能在 mouseDown 内部跟踪拖选：返回时鼠标若已松开，就在这里收尾
        if NSApp.currentEvent?.type == .leftMouseUp { onMouseUp?() }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onMouseUp?()
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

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

    override func mouseMoved(with event: NSEvent) {
        if updateRegionCursor(event.modifierFlags, at: convert(event.locationInWindow, from: nil)) { return }
        super.mouseMoved(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return }
        // 只在刚才显示的是十字光标时换回来，按 ⌘ 等其他修饰键不影响 PDFView 自己的光标
        let wasCrosshair = showsCrosshair
        if !updateRegionCursor(event.modifierFlags, at: point), wasCrosshair { NSCursor.arrow.set() }
    }

    private var showsCrosshair = false

    /// 框选模式下，鼠标在页面上时显示十字光标。
    private func updateRegionCursor(_ flags: NSEvent.ModifierFlags, at point: CGPoint) -> Bool {
        guard wantsRegion(flags), page(for: point, nearest: false) != nil else {
            showsCrosshair = false
            return false
        }
        NSCursor.crosshair.set()
        showsCrosshair = true
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let window, let contextItems else { return }
        onMouseDown?()
        let text = currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = contextItems(text?.isEmpty == false ? text : nil)
        PopMenu.shared.show(items, placement: .at(window.convertPoint(toScreen: event.locationInWindow)), in: window)
    }
}
