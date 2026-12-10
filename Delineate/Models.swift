import CryptoKit
import Foundation

/// The diagram type a block asks for. `auto` lets the model choose.
nonisolated enum DiagramKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, flowchart, sequence, state, er, `class`, mindmap, timeline, gantt, journey, quadrant
    /// Mockups: interactive HTML prototypes at three levels of finish.
    case wireframe, lofi, hifi

    static let diagrams: [DiagramKind] = allCases.filter { !$0.isMockup }
    static let mockups: [DiagramKind] = [.wireframe, .lofi, .hifi]

    /// Mockups are written as HTML and run in a frame; everything else is Mermaid.
    var isMockup: Bool {
        switch self {
        case .wireframe, .lofi, .hifi: true
        default: false
        }
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .auto: "Auto"
        case .flowchart: "Flowchart"
        case .sequence: "Sequence"
        case .state: "State"
        case .er: "Entity Relationship"
        case .class: "Class"
        case .mindmap: "Mind Map"
        case .timeline: "Timeline"
        case .gantt: "Gantt"
        case .journey: "Journey"
        case .quadrant: "Quadrant"
        case .wireframe: "Wireframe"
        case .lofi: "Lo-fi"
        case .hifi: "Hi-fi"
        }
    }

    /// The Mermaid keyword that opens this kind of diagram.
    var keyword: String? {
        switch self {
        case .auto, .wireframe, .lofi, .hifi: nil
        case .flowchart: "flowchart"
        case .sequence: "sequenceDiagram"
        case .state: "stateDiagram-v2"
        case .er: "erDiagram"
        case .class: "classDiagram"
        case .mindmap: "mindmap"
        case .timeline: "timeline"
        case .gantt: "gantt"
        case .journey: "journey"
        case .quadrant: "quadrantChart"
        }
    }

    var symbol: String {
        switch self {
        case .auto: "sparkles"
        case .flowchart: "arrow.triangle.branch"
        case .sequence: "arrow.left.arrow.right"
        case .state: "circle.dotted.circle"
        case .er: "tablecells"
        case .class: "square.stack.3d.up"
        case .mindmap: "brain"
        case .timeline: "calendar.day.timeline.left"
        case .gantt: "chart.bar.xaxis"
        case .journey: "figure.walk"
        case .quadrant: "square.grid.2x2"
        case .wireframe: "rectangle.dashed"
        case .lofi: "rectangle.split.2x1"
        case .hifi: "macwindow"
        }
    }
}

nonisolated struct CanvasView: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var k: Double
}

/// A diagram drawn from a block's text, in one particular type.
nonisolated struct Rendition: Codable, Equatable, Sendable {
    var title = ""
    /// Mermaid source (or, for a mockup, the HTML document) of the last version that drew successfully.
    var source = ""
    /// Digest of the text this was drawn from. A match means it is still current.
    var digest: String?
    /// Which line of the text each labelled thing in the drawing came from. Absent on drawings
    /// made before this was recorded, and on mockups.
    var links: [Link]?

    /// One drawn thing and the line it came from. Lines count from 1, as the model was shown them.
    nonisolated struct Link: Codable, Equatable, Sendable {
        var line: Int
        var label: String
    }

    /// What the canvas needs to show this drawing.
    var payload: [String: Any] {
        ["source": source, "title": title, "links": (links ?? []).map { ["line": $0.line, "label": $0.label] }]
    }

    /// The payload for a panel with nothing drawn.
    static var emptyPayload: [String: Any] { Rendition().payload }
}

/// One diagram slot beside an input. It shows the block's rendition for its type.
nonisolated struct Panel: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var kind = DiagramKind.auto
    /// Tucked into the input's stack as a thumbnail. Absent means open.
    var collapsed: Bool?
    /// A locked diagram's own copy of what it showed when it was locked. While this is set the
    /// panel ignores edits to the text and shows this, whatever the block draws afterwards.
    var frozen: Rendition?

    var isLocked: Bool { frozen != nil }
}

/// One input on a canvas: what the person wrote, and the diagrams drawn from it.
nonisolated struct Block: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var x: Double
    var y: Double
    /// Rich text as the editor holds it.
    var html = ""
    /// The same content as a plain outline, which is what the model reads.
    var text = ""
    /// The diagrams shown beside the input, left to right. Never empty.
    var panels = [Panel()]
    /// Every type drawn so far, keyed by `DiagramKind.rawValue`. Switching a panel back to a
    /// type that is still current for the text shows it again without asking Claude.
    var renditions: [String: Rendition] = [:]

    func rendition(_ kind: DiagramKind) -> Rendition? { renditions[kind.rawValue] }

    /// What a panel shows: its locked copy if it has one, otherwise the live drawing for its type.
    func shown(by panel: Panel) -> Rendition? { panel.frozen ?? rendition(panel.kind) }

    /// Panels that follow the text. Locked ones are left out of every redraw.
    var livePanels: [Panel] { panels.filter { !$0.isLocked } }

    /// Whether a locked panel's copy was drawn from text that has since been edited.
    func isStale(_ panel: Panel) -> Bool {
        guard let frozen = panel.frozen else { return false }
        return frozen.digest != Block.digest(text: notes)
    }

    var notes: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether the rendition for `kind` was drawn from the text as it stands now.
    func isCurrent(_ kind: DiagramKind) -> Bool {
        guard let rendition = rendition(kind), !rendition.source.isEmpty else { return false }
        return rendition.digest == Block.digest(text: notes)
    }

    static func digest(text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated extension Block {
    /// Fields from the first version of the format, when a block had exactly one diagram.
    private enum LegacyKeys: String, CodingKey {
        case kind, title, source, inputDigest
    }

    private enum Keys: String, CodingKey {
        case id, x, y, html, text, panels, renditions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        id = try values.decode(UUID.self, forKey: .id)
        x = try values.decode(Double.self, forKey: .x)
        y = try values.decode(Double.self, forKey: .y)
        html = try values.decodeIfPresent(String.self, forKey: .html) ?? ""
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""

        if let panels = try values.decodeIfPresent([Panel].self, forKey: .panels), !panels.isEmpty {
            self.panels = panels
            renditions = try values.decodeIfPresent([String: Rendition].self, forKey: .renditions) ?? [:]
            return
        }

        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let kind = try legacy.decodeIfPresent(DiagramKind.self, forKey: .kind) ?? .auto
        let source = try legacy.decodeIfPresent(String.self, forKey: .source) ?? ""
        panels = [Panel(kind: kind)]
        renditions = [:]
        if !source.isEmpty {
            let drawn = try legacy.decodeIfPresent(String.self, forKey: .inputDigest) != nil
            renditions[kind.rawValue] = Rendition(
                title: try legacy.decodeIfPresent(String.self, forKey: .title) ?? "",
                source: source,
                digest: drawn ? Block.digest(text: notes) : nil
            )
        }
    }
}

nonisolated struct Project: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    var updatedAt = Date()
    var blocks: [Block] = []
    var view: CanvasView?
}
