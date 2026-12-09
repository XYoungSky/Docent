import AppKit

/// 「课堂录音」窗口的内容：左边是录音（网页），右边是可以收起的录音问答（v2.3）。
/// 拖分隔条改问答的宽度，记在 UserDefaults；改窗口大小时问答保持宽度，录音那边跟着变，
/// 录音窄到最小宽度以后再缩问答（两边的最小宽度用约束表示，窗口的最小宽度是两者之和）。
final class RecordingsSplitView: NSSplitView, NSSplitViewDelegate {
    static let listMinWidth: CGFloat = 560
    static let paneMinWidth: CGFloat = 320
    static let paneMaxWidth: CGFloat = 640
    private static let widthKey = "recordings.chatWidth"

    private(set) var pane: NSView?

    init(list: NSView) {
        super.init(frame: list.frame)
        isVertical = true
        dividerStyle = .thin
        delegate = self
        addArrangedSubview(list)
        setHoldingPriority(.defaultLow, forSubviewAt: 0)
        let minimum = list.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.listMinWidth)
        minimum.priority = NSLayoutConstraint.Priority(999)
        minimum.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 上次拖到的问答宽度。
    var paneWidth: CGFloat {
        let saved = UserDefaults.standard.double(forKey: Self.widthKey)
        return saved > 0 ? min(max(CGFloat(saved), Self.paneMinWidth), Self.paneMaxWidth) : 380
    }

    /// 两边都放得下要多宽。
    var widthWithPane: CGFloat { Self.listMinWidth + dividerThickness + paneWidth }

    override var dividerColor: NSColor { Theme.borderNSColor }

    func showPane(_ view: NSView) {
        guard pane == nil else { return }
        let width = paneWidth
        pane = view
        if view.constraints.first(where: { $0.identifier == "paneMinWidth" }) == nil {
            let minimum = view.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.paneMinWidth)
            minimum.identifier = "paneMinWidth"
            minimum.priority = NSLayoutConstraint.Priority(999)
            minimum.isActive = true
        }
        addArrangedSubview(view)
        // 问答比录音更“守住”自己的宽度：改窗口大小时变的是录音那边
        setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 1)
        adjustSubviews()
        setPosition(max(Self.listMinWidth, bounds.width - width - dividerThickness), ofDividerAt: 0)
    }

    func hidePane() {
        guard let pane else { return }
        removeArrangedSubview(pane)
        pane.removeFromSuperview()
        self.pane = nil
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, Self.listMinWidth, bounds.width - Self.paneMaxWidth - dividerThickness)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, bounds.width - Self.paneMinWidth - dividerThickness)
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // 只在用户拖分隔条时记下（改窗口大小时问答本来就保持宽度）
        guard let pane, inLiveResize == false, window?.inLiveResize == false,
              pane.frame.width >= Self.paneMinWidth else { return }
        UserDefaults.standard.set(Double(pane.frame.width), forKey: Self.widthKey)
    }
}
