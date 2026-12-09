import AppKit
import CoreGraphics
import Testing
@testable import Docent

/// 菜单只在真的滚动时关掉（v2.3）：两指按下触控板点右键时，系统会发 phase 为 mayBegin / cancelled、位移为 0 的滚动事件，
/// 手指一滚还有一两个点的位移；以前会把刚弹出的菜单关掉（闪一下就没了）。
@Suite("菜单：滚动时关闭")
struct PopMenuScrollTests {
    /// 造一个滚动事件。phase 用 CGEvent 的原始值：1 began、2 changed、4 ended、8 cancelled、128 mayBegin；
    /// trackpad 为 false 时是鼠标滚轮（按行滚、不连续）。
    private func scroll(phase: Int64 = 0, dy: Int32, trackpad: Bool = true) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: trackpad ? .pixel : .line,
                                      wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: trackpad ? 1 : 0)
        return try #require(NSEvent(cgEvent: cg))
    }

    private func feed(_ gate: inout ScrollGate, _ event: NSEvent) -> Bool {
        gate.shouldDismiss(phase: event.phase, precise: event.hasPreciseScrollingDeltas,
                           deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
    }

    @Test("两指按下：放上、手指一滚、抬起，都不关菜单")
    func twoFingerClick() throws {
        var gate = ScrollGate()
        #expect(try !feed(&gate, scroll(phase: 128, dy: 0)))   // mayBegin
        #expect(try !feed(&gate, scroll(phase: 1, dy: 0)))     // began，还没动
        #expect(try !feed(&gate, scroll(phase: 2, dy: -2)))    // 按下时滚了两个点
        #expect(try !feed(&gate, scroll(phase: 2, dy: 1)))
        #expect(try !feed(&gate, scroll(phase: 8, dy: 0)))     // cancelled
    }

    @Test("触控板真的滑动了才关")
    func trackpadScroll() throws {
        var gate = ScrollGate()
        #expect(try !feed(&gate, scroll(phase: 1, dy: -3)))
        #expect(try feed(&gate, scroll(phase: 2, dy: -6)))
    }

    @Test("鼠标滚轮转一格就关")
    func mouseWheel() throws {
        var gate = ScrollGate()
        let event = try scroll(dy: -1, trackpad: false)
        #expect(!event.hasPreciseScrollingDeltas)
        #expect(feed(&gate, event))
    }
}
