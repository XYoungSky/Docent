import AppKit
import WebKit

// 装着网页的窗口共用的部分：图表预览、学习路线图、「课堂录音」三个浮动面板，以及 AI 面板的讲解区。

/// 浮在主窗口上方的面板：可以成为 key window（网页里能打字），Esc 关闭；app 不在前台时隐藏。
final class FloatingPanel: NSPanel {
    var onClose: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        onClose?()
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    /// 三个面板共同的样式：标题栏透明、内容铺满，浮动、app 不在前台时隐藏，关闭后不释放（再打开时复用）。
    static func make(size: NSSize, minSize: NSSize, title: String = "", background: NSColor, content: NSView) -> FloatingPanel {
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        panel.title = title
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = background
        panel.minSize = minSize
        panel.contentView = content
        return panel
    }

    /// 第一次打开时放在主窗口右侧、上下居中，不超出屏幕；之后按 `autosaveName` 记住用户放的位置。
    /// - Parameter heightFraction: 高度占主窗口的比例（不低于 520，不高于屏幕）。
    func placeBesideMainWindow(autosaveName: String, width: CGFloat, heightFraction: CGFloat) {
        if setFrameUsingName(autosaveName) { return }
        let parent = NSApp.mainWindow ?? NSApp.readerWindow
        let screen = parent?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let area = parent?.frame ?? visible
        let width = min(width, visible.width - 40), height = min(max(area.height * heightFraction, 520), visible.height - 40)
        var origin = NSPoint(x: area.maxX - width - 24, y: area.midY - height / 2)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - height - 8)
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: false)
        setFrameAutosaveName(autosaveName)
    }
}

/// 浮动面板里的网页：把触控板捏合、智能缩放转发给网页，由网页自己缩放；顶部拖动条和 ⌥ + 拖动用来移动窗口。
final class PanelWebView: WKWebView {
    /// 顶部这么高的区域用来拖动窗口（和标题栏同高，红绿灯在这一行）。与 figure.css 的 #drag-strip 一致。
    static let dragStripHeight: CGFloat = 28

    var onMagnify: ((CGFloat, NSPoint) -> Void)?
    var onSmartMagnify: ((NSPoint) -> Void)?
    /// ⌥ 按下 / 松开，网页据此切换光标。
    var onModifiersChanged: ((Bool) -> Void)?
    private var optionDown = false

    /// 网页发来的消息（`webkit.messageHandlers.<handler>.postMessage`）交给 `receive`；面板不被网页强引用。
    @MainActor
    static func make(size: NSSize, handler: String, receive: @escaping @MainActor (Any) -> Void) -> PanelWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(ScriptMessageProxy(receive), name: handler)
        let webView = PanelWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    /// 移动窗口要在原生端同步处理：`performDrag(with:)` 需要原始的按下事件，
    /// 让网页 postMessage 通知过来时已经晚了。拖动窗口时不交给网页，图表也就不会跟着平移。
    override func mouseDown(with event: NSEvent) {
        let option = event.modifierFlags.contains(.option)
        if let window, option || pagePoint(event).y < Self.dragStripHeight {
            window.performDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        let option = event.modifierFlags.contains(.option)
        guard option != optionDown else { return }
        optionDown = option
        onModifiersChanged?(option)
    }

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification, pagePoint(event))
    }

    override func smartMagnify(with event: NSEvent) {
        onSmartMagnify?(pagePoint(event))
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.items.removeAll()
        super.willOpenMenu(menu, with: event)
    }

    /// 窗口坐标 → 网页坐标（左上为原点）。
    private func pagePoint(_ event: NSEvent) -> NSPoint {
        let local = convert(event.locationInWindow, from: nil)
        return isFlipped ? local : NSPoint(x: local.x, y: bounds.height - local.y)
    }
}

extension WKWebView {
    /// 打开 `Resources/Web` 里的一个页面，页面可以读同一目录下的脚本、样式和第三方库。
    /// 找不到网页资源时返回 false。
    @discardableResult
    func loadWebPage(_ name: String) -> Bool {
        guard let directory = WebAssets.directory else { return false }
        loadFileURL(directory.appendingPathComponent(name), allowingReadAccessTo: directory)
        return true
    }

    /// 调用网页里的函数，参数编码成 JSON 传进去，例如 `callFunction("Roadmap.show", [payload], log: "roadmap")`。
    /// 参数里有 JSON 表示不了的值（NaN、无穷大、不认识的类型）时不调用：JSONSerialization 碰到它们会直接抛 ObjC 异常
    /// 让应用崩溃，`try?` 接不住，所以先用 `isValidJSONObject` 检查（包进数组里检查，单独的字符串、数字也能查）。
    /// - Parameter log: 出错时写进系统日志的前缀，分清是哪个页面。
    func callFunction(_ function: String, _ arguments: [Any], log: String) {
        var encoded: [String] = []
        for argument in arguments {
            guard JSONSerialization.isValidJSONObject([argument]),
                  let data = try? JSONSerialization.data(withJSONObject: argument, options: [.fragmentsAllowed]),
                  let json = String(data: data, encoding: .utf8) else {
                NSLog("PPTReader \(log): arguments of \(function) can't be encoded as JSON; not called")
                return
            }
            encoded.append(json)
        }
        evaluateJavaScript("\(function)(\(encoded.joined(separator: ",")))") { _, error in
            if let error { NSLog("PPTReader \(log) JS error: \(error)") }
        }
    }
}

/// 不强引用接收者的脚本消息处理器（`WKUserContentController` 会一直持有它）。
final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private let handler: @MainActor (Any) -> Void

    init(_ handler: @escaping @MainActor (Any) -> Void) {
        self.handler = handler
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { handler(body) }
    }
}

enum WebAssets {
    /// .app 中位于 Contents/Resources/Web；用 `swift run` 开发时向上查找仓库里的 Resources/Web。
    static let directory: URL? = {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Web"),
           fm.fileExists(atPath: bundled.appendingPathComponent("index.html").path) {
            return bundled
        }
        var url = Bundle.main.executableURL?.deletingLastPathComponent()
        while let current = url, current.path != "/" {
            let candidate = current.appendingPathComponent("Resources/Web")
            if fm.fileExists(atPath: candidate.appendingPathComponent("index.html").path) { return candidate }
            url = current.deletingLastPathComponent()
        }
        return nil
    }()
}

extension NSApplication {
    /// 主窗口（课件和 AI 面板所在的那个）。`mainWindow` 在设置窗口或统计窗口在前面时会是它们，
    /// 浮动面板定位、点按后回到主窗口时用这个找。SwiftUI 给 `Window(id: "main")` 的窗口的 identifier 以 main 开头；
    /// 万一认不出，再按标题（`AppInfo.name`）找。
    var readerWindow: NSWindow? {
        windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } ?? windows.first { $0.title == AppInfo.name }
    }
}
