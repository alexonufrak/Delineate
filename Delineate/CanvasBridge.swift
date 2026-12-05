import AppKit
import SwiftUI
import WebKit

/// Owns the web view that draws the canvas and passes messages to and from its page.
final class CanvasBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    var onMessage: (([String: Any]) -> Void)?

    /// Navigations a mockup attempted and was refused.
    private(set) var refusedNavigations = 0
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
        webView.navigationDelegate = self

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
        // Mockups are pages Claude wrote, running in frames inside the canvas. Only the canvas
        // itself may talk to the app.
        guard message.frameInfo.isMainFrame else { return }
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

extension CanvasBridge {
    /// The canvas is a bundled file and a mockup is an inline document. Nothing in the web view
    /// may navigate anywhere else, so a prototype can't load a remote page or replace the canvas.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = action.targetFrame, let url = action.request.url else { return .cancel }
        if target.isMainFrame { return url.isFileURL && action.navigationType == .other ? .allow : .cancel }
        if url.scheme == "about" { return .allow }
        refusedNavigations += 1
        return .cancel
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
