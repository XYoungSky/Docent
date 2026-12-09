import SwiftUI

// 文字「逐行印出」：出现时被一道边缘柔和的遮罩从左到右揭开，像打印头或荧光笔划过；一段里有好几行时一行接一行，
// 整页里按上下位置先后开始，从上到下一行接一行。用在设置和学习统计窗口：切换分区、切换时间段时文字这样出现，
// 按钮、输入框只跟着页面淡入。

extension View {
    /// 让这段文字逐行印出。
    /// - Parameters:
    ///   - lineHeight: 一行大约多高，用来把多行文字分成一行行先后揭开。
    ///   - key: 变了就重新印一遍（比如统计数字换了时间段、说明文字换了内容）。
    ///   - cascade: 按在页里的上下位置错开开始；跟着鼠标出现的提示不用等，传 false。
    func printReveal(lineHeight: CGFloat = 16, key: AnyHashable? = nil, cascade: Bool = true) -> some View {
        modifier(PrintReveal(lineHeight: lineHeight, key: key, cascade: cascade))
    }

    /// 一页的范围：页里的文字按在这一页里的上下位置决定先后。
    func printRevealPage() -> some View {
        coordinateSpace(name: PrintReveal.space)
    }
}

private struct PrintReveal: ViewModifier {
    static let space = "printReveal"
    /// 最靠下的文字比最上面的晚开始多久。
    private static let stagger = 0.22
    /// 再往下的文字都按最晚的算（页面底下看不到的部分不必再等）。
    private static let depth: CGFloat = 520

    let lineHeight: CGFloat
    let key: AnyHashable?
    let cascade: Bool
    @ViewState private var progress: Double = Motion.reduced ? 1 : 0
    @ViewState private var delay = 0.0

    func body(content: Content) -> some View {
        content
            .modifier(PrintMask(progress: progress, lineHeight: lineHeight))
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear {
                        if cascade {
                            let y = proxy.frame(in: .named(Self.space)).minY
                            delay = Double(min(max(y, 0), Self.depth) / Self.depth) * Self.stagger
                        }
                        reveal()
                    }
                }
            }
            .onChange(of: key) { _, _ in
                guard Motion.print != nil else { return }
                // 先不带动画地盖上，下一轮再揭开：同一轮里改成 0 又改成 1，SwiftUI 会合并成不变
                var hide = Transaction()
                hide.disablesAnimations = true
                withTransaction(hide) { progress = 0 }
                DispatchQueue.main.async { reveal() }
            }
    }

    private func reveal() {
        guard let animation = Motion.print else {
            progress = 1
            return
        }
        withAnimation(animation.delay(delay)) { progress = 1 }
    }
}

/// 按进度画出遮罩：已经印出的部分不透明，正在印的地方有一段渐变的软边，还没印到的透明。
private struct PrintMask: ViewModifier, Animatable {
    var progress: Double
    let lineHeight: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.mask {
            if progress >= 1 {
                // 印完后不再裁切：字形可能略微超出文字框（比如下伸部分）
                Rectangle().padding(-8)
            } else {
                Canvas { context, size in
                    Self.draw(progress, lineHeight: lineHeight, in: &context, size: size)
                }
            }
        }
    }

    private static func draw(_ progress: Double, lineHeight: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        guard progress > 0, size.width > 0, size.height > 0 else { return }
        let lines = max(1, Int((size.height + 2) / max(lineHeight, 1)))
        let height = size.height / CGFloat(lines)
        // 软边的宽度：短的文字窄一些，免得整段一直是半透明的
        let edge = min(28, max(size.width * 0.35, 8))
        for line in 0..<lines {
            // 每一行占总进度里的一段，前一行印完才开始下一行
            let local = min(max(progress * Double(lines) - Double(line), 0), 1)
            guard local > 0 else { break }
            let strip = CGRect(x: 0, y: CGFloat(line) * height, width: size.width, height: height).insetBy(dx: 0, dy: -0.5)
            let head = CGFloat(local) * (size.width + edge)
            if head - edge >= size.width {
                context.fill(Path(strip), with: .color(.black))
                continue
            }
            var shown = strip
            shown.size.width = min(head, size.width)
            context.fill(Path(shown), with: .linearGradient(Gradient(colors: [.black, .clear]),
                                                            startPoint: CGPoint(x: head - edge, y: strip.midY),
                                                            endPoint: CGPoint(x: head, y: strip.midY)))
        }
    }
}
