import AppKit
import Testing
@testable import Docent

/// 「课堂录音」窗口打开、收起录音问答时窗口大小的计算（v2.3）。
@Suite("录音问答：窗口大小")
struct DrawerFramesTests {
    /// 用户的屏幕：可用区域 1470 × 923。
    private let screen = NSRect(x: 0, y: 0, width: 1470, height: 923)

    @Test("点开问答：录音那边保持原来的宽度，右边放不下就往左挪")
    func openKeepsMain() throws {
        let window = NSRect(x: 506, y: 101, width: 940, height: 720)
        let frame = try #require(DrawerFrames.opened(window: window, chrome: 0, mainWidth: 940, drawerWidth: 380,
                                                     screen: screen, keepMain: true))
        #expect(frame.width == 1321)
        #expect(frame.maxX == screen.maxX)
        #expect(frame.minY == window.minY && frame.height == window.height)
    }

    @Test("点开问答：屏幕不够宽时到屏幕宽为止")
    func openClampsToScreen() throws {
        let window = NSRect(x: 100, y: 101, width: 1400, height: 720)
        let frame = try #require(DrawerFrames.opened(window: window, chrome: 0, mainWidth: 1400, drawerWidth: 380,
                                                     screen: screen, keepMain: true))
        #expect(frame.width == 1470 && frame.minX == 0)
    }

    @Test("打开窗口时问答本来就开着：只补到最小宽度，重新启动不会越来越宽")
    func reopenOnlyToMinimum() throws {
        let minimum = DrawerContainerView.mainMinWidth + 1 + 380
        // 上次是 940（旧版本的窗口，里面已经带着问答）：补到最小宽度
        let narrow = NSRect(x: 506, y: 101, width: 940, height: 720)
        let frame = try #require(DrawerFrames.opened(window: narrow, chrome: 0, mainWidth: 940, drawerWidth: 380,
                                                     screen: screen, keepMain: false))
        #expect(frame.width == minimum)
        // 用户开着问答把窗口改成 1200 后退出：下次启动还是 1200，不再加宽
        let resized = NSRect(x: 300, y: 101, width: 1200, height: 720)
        #expect(DrawerFrames.opened(window: resized, chrome: 0, mainWidth: 1200, drawerWidth: 380,
                                    screen: screen, keepMain: false) == nil)
    }

    @Test("收起：还原成加宽前的大小；挪过位置按挪过的还原；改过大小不还原")
    func restore() throws {
        let before = NSRect(x: 506, y: 101, width: 940, height: 720)
        let after = NSRect(x: 149, y: 101, width: 1321, height: 720)
        #expect(DrawerFrames.restored(current: after, before: before, after: after, midway: false) == before)
        let moved = after.offsetBy(dx: -50, dy: 30)
        #expect(DrawerFrames.restored(current: moved, before: before, after: after, midway: false)
                == NSRect(x: 456, y: 131, width: 940, height: 720))
        let resized = NSRect(x: 149, y: 101, width: 1200, height: 720)
        #expect(DrawerFrames.restored(current: resized, before: before, after: after, midway: false) == nil)
        // 加宽动画播到一半就收起：直接回到加宽前
        let halfway = NSRect(x: 330, y: 101, width: 1130, height: 720)
        #expect(DrawerFrames.restored(current: halfway, before: before, after: after, midway: true) == before)
    }

    @Test("上次退出前记下的加宽：窗口还是加宽后的宽度才算数")
    func stored() throws {
        let window = NSRect(x: 149, y: 101, width: 1321, height: 720)
        let pair = try #require(DrawerFrames.stored([940, 1321, 357], window: window))
        #expect(pair.before == NSRect(x: 506, y: 101, width: 940, height: 720))
        #expect(pair.after == window)
        #expect(DrawerFrames.stored([940, 1321, 357], window: NSRect(x: 149, y: 101, width: 1100, height: 720)) == nil)
        #expect(DrawerFrames.stored(nil, window: window) == nil)
        #expect(DrawerFrames.stored([1321, 940, 0], window: window) == nil)
    }
}
