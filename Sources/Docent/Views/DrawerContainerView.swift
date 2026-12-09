import AppKit
import QuartzCore

/// 「课堂录音」窗口的内容（v2.3）：左边是录音（网页），右边是可以开合的录音问答。
///
/// 开合和主窗口的 AI 面板一样（`PanelContainerView`）：问答保持自己的宽度、整体滑进滑出，录音那边每一帧跟着伸缩，
/// 时长和曲线相同（`PanelMotion`），由显示器刷新驱动。打开问答的同时把窗口加宽一个问答的宽度（同一条曲线），
/// 录音那边保持原来的宽度、不被挤窄（屏幕放不下时才变窄，最窄 `mainMinWidth`）；收起时再还原（期间用户没改过窗口大小时）。
/// 拖分隔线改问答的宽度，记在 UserDefaults。
final class DrawerContainerView: NSView {
    /// 录音那边（网页）最窄多宽：左边的列表 236，加上详情能正常排下标题、播放条、标签页的宽度。
    /// 以前是 560，列表开着时详情只剩 320 多，标签页一个字一行、播放按钮被压扁（v2.3 实机反馈）。
    static let mainMinWidth: CGFloat = 720
    static let drawerRange: ClosedRange<CGFloat> = 320...640
    private static let widthKey = "recordings.chatWidth"
    /// 打开问答时窗口加宽了多少：[加宽前的宽度, 加宽后的宽度, 加宽时往左挪了多少]。
    /// 开着问答退出时，窗口记住的大小里已经带着问答；下次启动据此不再加宽，收起时也能还原。
    private static let wideningKey = "recordings.chatWidening"

    private struct Transition {
        var from: CGFloat
        var to: CGFloat
        var start: CFTimeInterval
        /// 窗口同时从哪里变到哪里（不用改窗口大小时为空）。
        var window: (from: NSRect, to: NSRect)?
        /// 动画期间问答的宽度固定不变（按打开状态下的窗口宽度算），里面的内容不重排。
        var drawerWidth: CGFloat
    }

    private let main: NSView
    private let divider = DividerLine()
    private let grip = ResizeGrip()
    private(set) var drawer: NSView?
    private var drawerWidth: CGFloat
    /// 0 = 收起，1 = 打开。
    private var progress: CGFloat = 0
    private var transition: Transition?
    /// 打开时为了放下问答加宽了窗口：加宽前、加宽后的窗口位置。收起动画结束后清掉。
    private var widening: (before: NSRect, after: NSRect)? {
        didSet {
            if let widening {
                UserDefaults.standard.set([Double(widening.before.width), Double(widening.after.width),
                                           Double(widening.before.minX - widening.after.minX)], forKey: Self.wideningKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.wideningKey)
            }
        }
    }
    private var link: CADisplayLink?
    private var dragOrigin: CGFloat?

    init(main: NSView) {
        self.main = main
        let saved = UserDefaults.standard.double(forKey: Self.widthKey)
        drawerWidth = saved > 0 ? min(max(CGFloat(saved), Self.drawerRange.lowerBound), Self.drawerRange.upperBound) : 380
        super.init(frame: main.frame)
        clipsToBounds = true
        addSubview(main)
        addSubview(divider)
        addSubview(grip)
        divider.isHidden = true
        grip.isHidden = true
        grip.onDrag = { [weak self] delta, phase in self?.resize(-delta, phase: phase) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// 打开着（或者正在打开）。
    var isOpen: Bool { (transition?.to ?? progress) > 0 }

    /// 问答打开时窗口最窄多宽：录音和问答都不小于各自的最小宽度。
    var minimumWidthWithDrawer: CGFloat { Self.mainMinWidth + 1 + Self.drawerRange.lowerBound }

    /// 放进问答的视图（第一次打开前调用；之后一直留着，收起时隐藏）。
    func setDrawer(_ view: NSView) {
        guard drawer !== view else { return }
        drawer?.removeFromSuperview()
        drawer = view
        view.isHidden = progress == 0
        addSubview(view, positioned: .below, relativeTo: divider)
        needsLayout = true
    }

    func setOpen(_ open: Bool, animated: Bool) {
        let target: CGFloat = open ? 1 : 0
        guard (transition?.to ?? progress) != target else { return }
        // 上一个动画还在改窗口大小时又反过来：从当前的样子回到原来的目标，不停在半路
        let midway = transition?.window != nil
        var windowMotion: (from: NSRect, to: NSRect)?
        if let window {
            if open, !window.isVisible, progress == 0, let stored = storedWidening(for: window) {
                // 打开窗口时问答本来就开着、窗口是上次开着问答时的大小：已经带着问答了，不再加宽
                widening = stored
            } else if let to = open ? widenedFrame(for: window, midway: midway) : restoredFrame(for: window, midway: midway) {
                windowMotion = (window.frame, to)
            }
        }
        // 打开状态下容器有多宽：打开时按窗口变完以后，收起时按现在；半路反过来时沿用正在用的宽度，不跳
        let openWidth = open ? bounds.width + ((windowMotion?.to.width ?? 0) - (windowMotion?.from.width ?? 0)) : bounds.width
        let frozen = transition?.drawerWidth ?? fittedDrawerWidth(in: openWidth)

        guard animated, !Motion.reduced, window?.isVisible == true else {
            if let windowMotion { window?.setFrame(windowMotion.to, display: true) }
            transition = nil
            progress = target
            if !open { widening = nil }
            needsLayout = true
            return
        }
        transition = Transition(from: progress, to: target, start: CACurrentMediaTime(), window: windowMotion, drawerWidth: frozen)
        if link == nil {
            let link = displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    /// 打开时窗口变成多大（`DrawerFrames.opened`）；正在还原时又打开，回到加宽后的大小。
    private func widenedFrame(for window: NSWindow, midway: Bool) -> NSRect? {
        if midway, let widening {
            var frame = window.frame
            frame.origin.x = widening.after.minX
            frame.size.width = widening.after.width
            return frame
        }
        widening = nil
        let mainWidth = bounds.width - visibleDrawerWidth(drawerW: transition?.drawerWidth ?? fittedDrawerWidth(in: bounds.width))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        // 用户点开的（窗口显示着）：录音那边保持现在的宽度。打开窗口时问答本来就开着：记住的大小里已经带着问答，只补到最小宽度
        guard let frame = DrawerFrames.opened(window: window.frame, chrome: window.frame.width - bounds.width, mainWidth: mainWidth,
                                              drawerWidth: drawerWidth, screen: screen, keepMain: window.isVisible) else { return nil }
        widening = (window.frame, frame)
        return frame
    }

    /// 上次退出前记下的加宽（`DrawerFrames.stored`）；对不上就作废。
    private func storedWidening(for window: NSWindow) -> (before: NSRect, after: NSRect)? {
        let stored = DrawerFrames.stored(UserDefaults.standard.array(forKey: Self.wideningKey) as? [Double], window: window.frame)
        if stored == nil { UserDefaults.standard.removeObject(forKey: Self.wideningKey) }
        return stored
    }

    /// 收起时窗口变成多大（`DrawerFrames.restored`）；用户改过窗口大小就不还原。
    private func restoredFrame(for window: NSWindow, midway: Bool) -> NSRect? {
        guard let widening else { return nil }
        guard let frame = DrawerFrames.restored(current: window.frame, before: widening.before, after: widening.after, midway: midway) else {
            self.widening = nil
            return nil
        }
        return frame
    }

    /// 问答（连分隔线）现在露出来多宽，按像素取整。
    private func visibleDrawerWidth(drawerW: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        return ((drawerW + 1) * progress * scale).rounded() / scale
    }

    /// 容器这么宽时问答有多宽：录音那边至少留 `mainMinWidth`。
    private func fittedDrawerWidth(in width: CGFloat) -> CGFloat {
        min(drawerWidth, max(Self.drawerRange.lowerBound, width - Self.mainMinWidth - 1))
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let transition else {
            link.invalidate()
            self.link = nil
            return
        }
        let t = min(max((CACurrentMediaTime() - transition.start) / PanelMotion.duration, 0), 1)
        let eased = CGFloat(PanelMotion.curve(t))
        progress = transition.from + (transition.to - transition.from) * eased
        if let motion = transition.window, let window {
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * eased).rounded() }
            window.setFrame(NSRect(x: mix(motion.from.minX, motion.to.minX), y: motion.from.minY,
                                   width: mix(motion.from.width, motion.to.width), height: motion.from.height), display: true)
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if t >= 1 {
            if transition.to == 0 { widening = nil }
            self.transition = nil
            link.invalidate()
            self.link = nil
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        // 动画期间问答的宽度固定：窗口边加宽边打开时，问答从头到尾都是同一个宽度，里面的内容不重排
        let drawerW = transition?.drawerWidth ?? fittedDrawerWidth(in: width)
        let visible = visibleDrawerWidth(drawerW: drawerW)

        main.frame = NSRect(x: 0, y: 0, width: max(width - visible, 0), height: height)
        divider.frame = NSRect(x: width - visible, y: 0, width: 1, height: height)
        drawer?.frame = NSRect(x: width - visible + 1, y: 0, width: drawerW, height: height)
        grip.frame = NSRect(x: divider.frame.minX - 4, y: 0, width: 9, height: height)

        let shown = progress > 0
        drawer?.isHidden = !shown
        divider.isHidden = !shown
        // 动画中或收起时不响应拖动
        grip.isHidden = progress < 1
    }

    // MARK: - 拖动调整宽度

    private func resize(_ delta: CGFloat, phase: ResizeGrip.Phase) {
        switch phase {
        case .began, .changed:
            let origin = dragOrigin ?? drawerWidth
            dragOrigin = origin
            let limit = min(Self.drawerRange.upperBound, bounds.width - Self.mainMinWidth - 1)
            drawerWidth = min(max(origin + delta, Self.drawerRange.lowerBound), max(limit, Self.drawerRange.lowerBound))
            needsLayout = true
            layoutSubtreeIfNeeded()
        case .ended:
            dragOrigin = nil
            UserDefaults.standard.set(Double(drawerWidth), forKey: Self.widthKey)
        }
    }
}

/// 打开、收起问答时窗口大小的计算（纯函数，有单元测试）。
enum DrawerFrames {
    /// 打开问答时窗口变成多大；不用变时为空。往右加宽，右边没地方时往左挪，不超出屏幕。
    /// - Parameters:
    ///   - chrome: 窗口比内容宽多少（全尺寸内容的窗口是 0）。
    ///   - mainWidth: 录音那边现在多宽。
    ///   - keepMain: 用户点开的：录音那边保持现在的宽度（窗口加上一整个问答）。
    ///     为 false 时（打开窗口时问答本来就开着）：窗口记住的大小里已经带着问答，只补到录音那边的最小宽度，
    ///     不然每次启动都会再加宽一次。
    static func opened(window: NSRect, chrome: CGFloat, mainWidth: CGFloat, drawerWidth: CGFloat, screen: NSRect,
                       keepMain: Bool) -> NSRect? {
        let side = keepMain ? max(mainWidth, DrawerContainerView.mainMinWidth) : DrawerContainerView.mainMinWidth
        let wanted = min(chrome + side + 1 + drawerWidth, screen.width)
        guard wanted > window.width + 0.5 else { return nil }
        var frame = window
        frame.size.width = wanted
        frame.origin.x = min(max(frame.origin.x, screen.minX), screen.maxX - wanted)
        return frame
    }

    /// 收起时还原成加宽前的大小。打开后用户改过窗口大小就不还原（为空）；挪过位置就按挪过的位置还原。
    /// - Parameter midway: 加宽动画还没播完就收起：直接回到加宽前。
    static func restored(current: NSRect, before: NSRect, after: NSRect, midway: Bool) -> NSRect? {
        guard midway || (abs(current.width - after.width) < 0.5 && abs(current.height - after.height) < 0.5) else { return nil }
        let shift = midway ? 0 : current.minX - after.minX
        return NSRect(x: before.minX + shift, y: current.minY, width: before.width, height: current.height)
    }

    /// 上次退出前记下的加宽 [加宽前的宽度, 加宽后的宽度, 加宽时往左挪了多少]，窗口还是加宽后的宽度时才算数。
    static func stored(_ values: [Double]?, window: NSRect) -> (before: NSRect, after: NSRect)? {
        guard let values, values.count == 3, values[0] < values[1], abs(window.width - values[1]) < 0.5 else { return nil }
        return (NSRect(x: window.minX + values[2], y: window.minY, width: values[0], height: window.height), window)
    }
}
