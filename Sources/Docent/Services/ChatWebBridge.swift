import AppKit
import WebKit

enum WebEvent {
    case ready
    case gotoPage(Int)
    case copy(String)
    case retry(UUID)
    case regenerate(UUID)
    /// 回答被截断后接着写。
    case continueAnswer(UUID)
    case quick(QuickAction)
    case contextMenu(WebContextInfo)
    /// 点按图表放大查看。
    case figure([String: Any])
    /// 录音问答（v2.3）：点空状态里的建议问题。
    case ask(String)
    /// 录音问答：点回答里的录音时间 [mm:ss]（秒）。
    case seek(Double)
    /// 录音问答：点回答里的「课件名 第 N 页」（课件在 meta.decks 里的序号，页码从 1 开始）。
    case deckPage(Int, Int)
}

/// 讲解区右键时网页回传的信息。
struct WebContextInfo {
    var point: NSPoint
    var selection: String
    var link: URL?
    var messageID: UUID?
    var isAssistant: Bool
    var page: Int?
    /// 录音问答：右键点在录音时间上（秒）。
    var time: Double?
    /// 录音问答：右键点在课件页上时，课件在 meta.decks 里的序号。
    var deck: Int?
}

/// 讲解面板的 WKWebView 与 Swift 之间的桥。
@MainActor
final class ChatWebBridge: NSObject {
    let webView: WKWebView
    var onEvent: ((WebEvent) -> Void)?
    private(set) var isReady = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.suppressesIncrementalRendering = false
        webView = ChatWKWebView(frame: .zero, configuration: configuration)
        super.init()

        // super.init 之后才能引用 self；代理不强引用桥对象
        configuration.userContentController.add(ScriptMessageProxy { [weak self] body in self?.receive(body) }, name: "bridge")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        load()
    }

    private func load() {
        if !webView.loadWebPage("index.html") {
            webView.loadHTMLString("<p style='font:13px -apple-system;color:#c00;padding:20px'>Missing Resources/Web</p>", baseURL: nil)
        }
    }

    /// 调用网页中的函数，参数以 JSON 传入。
    func call(_ function: String, _ arguments: Any...) {
        guard isReady else { return }
        webView.callFunction(function, arguments, log: "chat")
    }

    fileprivate func receive(_ body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            onEvent?(.ready)
        case "gotoPage":
            if let page = dict["page"] as? Int { onEvent?(.gotoPage(page)) }
        case "copy":
            if let text = dict["text"] as? String { onEvent?(.copy(text)) }
        case "retry":
            if let id = (dict["id"] as? String).flatMap(UUID.init) { onEvent?(.retry(id)) }
        case "regenerate":
            if let id = (dict["id"] as? String).flatMap(UUID.init) { onEvent?(.regenerate(id)) }
        case "continue":
            if let id = (dict["id"] as? String).flatMap(UUID.init) { onEvent?(.continueAnswer(id)) }
        case "quick":
            if let action = (dict["action"] as? String).flatMap(QuickAction.init) { onEvent?(.quick(action)) }
        case "contextmenu":
            let x = dict["x"] as? Double ?? 0
            let y = dict["y"] as? Double ?? 0
            // 网页坐标（左上为原点）→ 屏幕坐标
            guard let window = webView.window else { return }
            let local = webView.isFlipped ? NSPoint(x: x, y: y) : NSPoint(x: x, y: webView.bounds.height - y)
            let point = window.convertPoint(toScreen: webView.convert(local, to: nil))
            onEvent?(.contextMenu(WebContextInfo(
                point: point,
                selection: dict["selection"] as? String ?? "",
                link: (dict["link"] as? String).flatMap(URL.init(string:)),
                messageID: (dict["id"] as? String).flatMap(UUID.init),
                isAssistant: dict["role"] as? String == "assistant",
                page: dict["page"] as? Int,
                time: (dict["time"] as? NSNumber)?.doubleValue,
                deck: dict["deck"] as? Int
            )))
        case "figure":
            onEvent?(.figure(dict))
        case "ask":
            if let text = dict["text"] as? String, !text.isEmpty { onEvent?(.ask(text)) }
        case "seek":
            if let time = (dict["time"] as? NSNumber)?.doubleValue { onEvent?(.seek(time)) }
        case "deckPage":
            if let deck = dict["deck"] as? Int, let page = dict["page"] as? Int { onEvent?(.deckPage(deck, page)) }
        case "log":
            NSLog("Docent web: \(dict["message"] ?? "")")
        default:
            break
        }
    }
}

extension ChatWebBridge: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.isFileURL && navigationAction.navigationType == .other { return .allow }
        if url.scheme == "about" { return .allow }
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        load()
    }
}

/// 去掉右键菜单中的“重新载入”等与网页浏览相关的项目。
private final class ChatWKWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let hidden: Set<String> = ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
                                   "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
                                   "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage"]
        menu.items.removeAll { hidden.contains($0.identifier?.rawValue ?? "") }
        super.willOpenMenu(menu, with: event)
    }
}
