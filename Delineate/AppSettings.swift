import Foundation
import Observation

/// Preferences, kept in UserDefaults.
@Observable
final class AppSettings {
    static let models: [(id: String, name: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude-haiku-5-5", "Claude Haiku 5.5"),
    ]
    static let efforts: [(id: String, name: String)] = [
        ("low", "Fast"),
        ("medium", "Balanced"),
        ("high", "Thorough"),
    ]
    /// How long the app waits after the last keystroke before redrawing.
    static let paces: [(id: String, name: String, pause: Duration)] = [
        ("quick", "Quick", .milliseconds(400)),
        ("normal", "Normal", .milliseconds(650)),
        ("relaxed", "Relaxed", .milliseconds(1400)),
    ]
    static let sidebarWidths: ClosedRange<Double> = 180...380

    @ObservationIgnored private let defaults: UserDefaults

    var model: String { didSet { defaults.set(model, forKey: "model") } }
    var effort: String { didSet { defaults.set(effort, forKey: "effort") } }
    /// Optional path to the `claude` binary, for installs in unusual places.
    var claudePath: String { didSet { defaults.set(claudePath, forKey: "claudePath") } }
    var lastProjectID: String? { didSet { defaults.set(lastProjectID, forKey: "lastProjectID") } }
    var pace: String { didSet { defaults.set(pace, forKey: "pace") } }
    /// "system", "light" or "dark".
    var appearance: String { didSet { defaults.set(appearance, forKey: "appearance") } }
    /// The wave that crosses the canvas when Claude finishes a first drawing or a prototype.
    var completionWave: Bool { didSet { defaults.set(completionWave, forKey: "completionWave") } }
    var sidebarWidth: Double { didSet { defaults.set(sidebarWidth, forKey: "sidebarWidth") } }
    /// Whether to ask GitHub, about once a day, if a newer version has been published.
    var checksForUpdates: Bool { didSet { defaults.set(checksForUpdates, forKey: "checksForUpdates") } }
    /// A newer version the person chose not to be reminded of in the sidebar. Empty for none.
    var skippedUpdate: String { didSet { defaults.set(skippedUpdate, forKey: "skippedUpdate") } }

    var typingPause: Duration { Self.paces.first { $0.id == pace }?.pause ?? .milliseconds(650) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        model = defaults.string(forKey: "model") ?? Self.models[0].id
        effort = defaults.string(forKey: "effort") ?? Self.efforts[0].id
        claudePath = defaults.string(forKey: "claudePath") ?? ""
        lastProjectID = defaults.string(forKey: "lastProjectID")
        pace = defaults.string(forKey: "pace") ?? "normal"
        appearance = defaults.string(forKey: "appearance") ?? "system"
        completionWave = defaults.object(forKey: "completionWave") as? Bool ?? true
        let width = defaults.double(forKey: "sidebarWidth")
        sidebarWidth = Self.sidebarWidths.contains(width) ? width : 224
        checksForUpdates = defaults.object(forKey: "checksForUpdates") as? Bool ?? true
        skippedUpdate = defaults.string(forKey: "skippedUpdate") ?? ""
    }
}
