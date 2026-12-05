import AppKit
import UniformTypeIdentifiers
import WebKit

/// Saves or copies a diagram the canvas has drawn.
enum DiagramExporter {
    enum Format {
        case svg, png, clipboardImage
    }

    /// `drawing` is what the canvas page's `exportSVG` returns.
    static func export(_ drawing: [String: Any], as format: Format, suggestedName: String) async {
        guard let svg = drawing["svg"] as? String else { return }

        switch format {
        case .svg:
            guard let url = await chooseDestination(name: suggestedName, type: .svg) else { return }
            write(Data(svg.utf8), to: url)

        case .png:
            guard let url = await chooseDestination(name: suggestedName, type: .png) else { return }
            guard let data = await pngData(for: drawing) else { return }
            write(data, to: url)

        case .clipboardImage:
            guard let data = await pngData(for: drawing), let image = NSImage(data: data) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
    }

    static func exportHTML(_ html: String, suggestedName: String) async {
        guard let url = await chooseDestination(name: suggestedName, type: .html) else { return }
        write(Data(html.utf8), to: url)
    }

    /// Opens a prototype as an ordinary page, outside the canvas frame.
    static func openInBrowser(_ html: String, named name: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Delineate/Prototypes", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: " ")
        let url = folder.appendingPathComponent("\(safe).html")
        do {
            try Data(html.utf8).write(to: url, options: .atomic)
            NSWorkspace.shared.open(url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private static func chooseDestination(name: String, type: UTType) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }

    private static func write(_ data: Data, to url: URL) {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Rasterises the SVG at 2x in an off-screen web view, the same engine that drew it.
    static func pngData(for drawing: [String: Any]) async -> Data? {
        guard let svg = drawing["svg"] as? String,
              let width = drawing["width"] as? Double, let height = drawing["height"] as? Double,
              width > 0, height > 0
        else { return nil }
        let background = drawing["background"] as? String ?? "#ffffff"
        let padding = 24.0
        let size = CGSize(width: ceil(width + padding * 2), height: ceil(height + padding * 2))
        let html = """
        <!doctype html><meta charset="utf-8">
        <style>html,body{margin:0;background:\(background)}body{padding:\(padding)px}svg{display:block}</style>
        \(svg)
        """
        let renderer = SnapshotRenderer(size: size)
        guard let image = await renderer.snapshot(html: html),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff)
        else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

private final class SnapshotRenderer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let size: CGSize
    private var loaded: CheckedContinuation<Void, Never>?

    init(size: CGSize) {
        self.size = size
        webView = WKWebView(frame: CGRect(origin: .zero, size: size))
        super.init()
        webView.navigationDelegate = self
    }

    func snapshot(html: String) async -> NSImage? {
        await withCheckedContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }
        // Give layout one beat so fonts and markers are painted.
        try? await Task.sleep(for: .milliseconds(120))
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(origin: .zero, size: size)
        configuration.snapshotWidth = NSNumber(value: Double(size.width) * 2)
        return try? await webView.takeSnapshot(configuration: configuration)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded?.resume()
        loaded = nil
    }
}
