import Foundation

/// Whether this Mac can draw: Claude Code is here, recent enough, and signed in.
///
/// The check is advice, never a gate. A draw is always attempted, and only a definite finding
/// counts as a problem: a question the install didn't answer stays unknown and raises nothing.
nonisolated struct Readiness: Sendable, Equatable {
    enum Problem: Sendable, Equatable {
        case notInstalled
        case outdated
        case notSignedIn
    }

    /// Where `claude` was found, if it was.
    var path: String?
    /// The version it reports, for display only. What decides "recent enough" is `missingOptions`.
    var version: String?
    /// Options every draw passes that this install doesn't list. Nil when it couldn't be asked.
    var missingOptions: [String]?
    /// Nil when the install couldn't say.
    var signedIn: Bool?

    /// The first thing to fix, in the order a person would have to fix them.
    var problem: Problem? {
        if path == nil { return .notInstalled }
        if let missingOptions, !missingOptions.isEmpty { return .outdated }
        if signedIn == false { return .notSignedIn }
        return nil
    }

    // MARK: Reading what the install says

    /// Pure, so the reading can be tested without launching anything.
    /// - Parameters:
    ///   - help: what `claude --help` printed
    ///   - versionOutput: what `claude --version` printed, such as "2.1.341 (Claude Code)"
    ///   - status: what `claude auth status` printed
    static func evaluate(path: String?, help: String?, versionOutput: String?, status: String?) -> Readiness {
        guard let path else { return Readiness() }
        return Readiness(
            path: path,
            version: versionOutput.flatMap(version(in:)),
            missingOptions: help.flatMap { missingOptions(inHelp: $0) },
            signedIn: status.flatMap(signedIn(inStatus:))
        )
    }

    static func version(in output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).first
            .map(String.init)
            .flatMap { $0.first?.isNumber == true ? $0 : nil }
    }

    /// The options a draw needs that the help text doesn't list. Nil if the text isn't a help
    /// page at all, so an install that prints something unexpected isn't called out of date.
    static func missingOptions(inHelp help: String, required: [String] = ClaudeRunner.requiredOptions) -> [String]? {
        let listed = Set(help.matches(of: /--[a-z][a-z-]*/).map { String($0.output) })
        guard listed.contains("--help") || listed.contains("--version") else { return nil }
        return required.filter { !listed.contains($0) }
    }

    /// `claude auth status` answers in JSON with a `loggedIn` field.
    static func signedIn(inStatus status: String) -> Bool? {
        guard let start = status.firstIndex(of: "{"), let end = status.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(status[start...end].utf8)) as? [String: Any]
        else { return nil }
        return object["loggedIn"] as? Bool
    }

    // MARK: Asking the install

    /// Finds Claude Code and asks it the three questions. Launches processes, so call it off the
    /// main thread.
    static func check(override: String?) -> Readiness {
        guard let executable = ClaudeRunner.locate(override: override) else { return Readiness() }
        return evaluate(
            path: executable.path,
            help: ClaudeRunner.ask(executable, ["--help"]),
            versionOutput: ClaudeRunner.ask(executable, ["--version"]),
            status: ClaudeRunner.ask(executable, ["auth", "status", "--json"])
        )
    }
}

// MARK: What to tell the person

nonisolated extension Readiness.Problem {
    /// A stable name, for the scripted run and debug launches.
    var name: String {
        switch self {
        case .notInstalled: "notInstalled"
        case .outdated: "outdated"
        case .notSignedIn: "notSignedIn"
        }
    }

    var title: String {
        switch self {
        case .notInstalled: "Install Claude Code"
        case .outdated: "Update Claude Code"
        case .notSignedIn: "Sign in to Claude Code"
        }
    }

    func advice(version: String?) -> String {
        switch self {
        case .notInstalled:
            "Delineate draws with Claude Code and can\u{2019}t find it on this Mac. Paste this into Terminal to install it."
        case .outdated:
            "\(version.map { "Claude Code \($0)" } ?? "The Claude Code") on this Mac is too old for Delineate. Paste this into Terminal to update it."
        case .notSignedIn:
            "Claude Code is installed but not signed in. Paste this into Terminal and sign in with your Claude account."
        }
    }

    /// What to run in Terminal to fix it.
    var command: String {
        switch self {
        case .notInstalled: "curl -fsSL https://claude.ai/install.sh | bash"
        case .outdated: "claude update"
        case .notSignedIn: "claude auth login"
        }
    }
}

nonisolated extension Readiness {
    /// One line of the list in Settings.
    struct Line: Identifiable, Equatable {
        enum State: Equatable { case passed, failed, unknown }

        let id: String
        var title: String
        var detail: String
        var state: State
    }

    /// The three checks, each with what was found. A check that depends on one that failed, or
    /// that the install didn't answer, is shown as not checked.
    var lines: [Line] {
        let installed = Line(
            id: "installed",
            title: path == nil ? "Not found" : "Installed",
            detail: path ?? "Install Claude Code, or enter where \u{201C}claude\u{201D} lives below.",
            state: path == nil ? .failed : .passed
        )

        var recent = Line(id: "recent", title: "Version", detail: "Not checked", state: .unknown)
        if path != nil, let missingOptions {
            let number = version.map { "Version \($0)" }
            if missingOptions.isEmpty {
                recent = Line(id: "recent", title: "Recent enough", detail: number ?? "Has everything Delineate uses", state: .passed)
            } else {
                recent = Line(
                    id: "recent", title: "Needs an update",
                    detail: "\(number.map { "\($0) is" } ?? "It is") too old. Run \u{201C}\(Problem.outdated.command)\u{201D} in Terminal.",
                    state: .failed
                )
            }
        }

        var account = Line(id: "account", title: "Sign-in", detail: "Not checked", state: .unknown)
        if path != nil, let signedIn {
            account = signedIn
                ? Line(id: "account", title: "Signed in", detail: "Drawing uses your Claude account", state: .passed)
                : Line(id: "account", title: "Not signed in", detail: "Run \u{201C}\(Problem.notSignedIn.command)\u{201D} in Terminal.", state: .failed)
        }

        return [installed, recent, account]
    }
}
