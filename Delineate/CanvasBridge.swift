import AppKit
import SwiftUI
import WebKit

/// Owns the web view that draws the canvas and passes messages to and from its page.
final class CanvasBridge: NSObject, WKScriptMessageHandler {
    let webView: WKWebView
    var onMessage: (([String: Any]) -> Void)?

    private var isReady = false
    private var waiting: [[String: Any]] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        #if DEBUG
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        #endif
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.add(self, name: "bridge")
        webView.setValue(false, forKey: "drawsBackground") // no white flash before the page paints
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false

        if let folder = Bundle.main.resourceURL?.appendingPathComponent("canvas", isDirectory: true) {
            webView.loadFileURL(folder.appendingPathComponent("index.html"), allowingReadAccessTo: folder)
        }
    }

    func send(_ type: String, _ payload: [String: Any] = [:]) {
        var message = payload
        message["type"] = type
        guard isReady else {
            waiting.append(message)
            return
        }
        deliver(message)
    }

    /// Calls a function on the page and returns what it returned.
    func call(_ script: String, arguments: [String: Any] = [:]) async -> Any? {
        try? await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
    }

    private func deliver(_ message: [String: Any]) {
        webView.callAsyncJavaScript(
            "window.Delineate.receive(message)",
            arguments: ["message": message],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "ready" {
            isReady = true
            onMessage?(body)
            waiting.forEach(deliver)
            waiting.removeAll()
            return
        }
        onMessage?(body)
    }
}

struct CanvasWebView: NSViewRepresentable {
    let bridge: CanvasBridge

    func makeNSView(context: Context) -> WKWebView { bridge.webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

/// Builds a menu item that runs a closure, for menus opened from the canvas.
func ActionMenuItem(_ title: String, symbol: String? = nil, checked: Bool = false, handler: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
    item.target = action
    item.representedObject = action // the item keeps its action alive
    item.state = checked ? .on : .off
    if let symbol {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    return item
}

private final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}
