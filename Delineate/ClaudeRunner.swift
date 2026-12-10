import Foundation

nonisolated struct DiagramRequest: Sendable {
    var notes: String
    var kind: DiagramKind
    var previousSource: String?
    var repairError: String?
    var model: String
    var effort: String
    var executable: URL
}

nonisolated struct DiagramResult: Sendable, Equatable {
    var diagramType: String
    var title: String
    var source: String
    var links: [Rendition.Link] = []
}

nonisolated enum ClaudeEvent: Sendable, Equatable {
    /// Source so far, cut at the last complete line.
    case partial(String)
    case finished(DiagramResult)
}

nonisolated enum ClaudeError: LocalizedError, Equatable {
    case notInstalled
    case notSignedIn
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "Claude Code isn't installed, or Delineate can't find it. Set its location in Settings."
        case .notSignedIn:
            "Claude Code isn't signed in. Run \u{201C}claude auth login\u{201D} in Terminal, then try again."
        case .failed(let message):
            message
        }
    }
}

/// Runs the Claude Code CLI in print mode and streams back the diagram as it is written.
nonisolated enum ClaudeRunner {
    /// A diagram is a few seconds of writing. A prototype is a whole HTML document.
    static func timeout(for kind: DiagramKind) -> TimeInterval { kind.isMockup ? 300 : 120 }

    /// Finds the `claude` binary. Apps launched from Finder don't inherit the shell's PATH,
    /// so the usual install locations are checked directly.
    static func locate(override: String? = nil) -> URL? {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let override, !override.trimmingCharacters(in: .whitespaces).isEmpty {
            candidates.append((override as NSString).expandingTildeInPath)
        }
        candidates += [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.local/bin/claude",
            "\(home)/.claude/local/claude",
            "\(home)/.bun/bin/claude",
        ]
        if let path = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        return locateWithLoginShell()
    }

    private static func locateWithLoginShell() -> URL? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lic", "command -v claude"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let path = String(decoding: data, as: UTF8.self)
            .split(separator: "\n").last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    static func arguments(for request: DiagramRequest) -> [String] {
        [
            "--print",
            "--model", request.model,
            "--effort", request.effort,
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            // A pure text-in, diagram-out call: no tools, no MCP servers, no user settings,
            // and nothing written to the session history.
            "--tools", "",
            "--strict-mcp-config",
            "--setting-sources", "",
            "--no-session-persistence",
            "--disable-slash-commands",
            "--system-prompt", DiagramPrompt.system(for: request.kind),
            "--json-schema", DiagramPrompt.schema(for: request.kind),
        ]
    }

    /// The options every draw passes. An install that doesn't list all of them can't draw,
    /// which is how Delineate tells that Claude Code is too old (see `Readiness`). Read from
    /// `arguments(for:)` itself, so the two can't drift apart.
    static var requiredOptions: [String] {
        let sample = DiagramRequest(
            notes: "", kind: .auto, previousSource: nil, repairError: nil,
            model: "", effort: "", executable: URL(fileURLWithPath: "/")
        )
        return arguments(for: sample).filter { $0.hasPrefix("--") }
    }

    /// Asks `claude` a short question (`--help`, `auth status`) and returns everything it
    /// printed, or nil if it couldn't be run or didn't answer in time. Blocks until then, so
    /// call it off the main thread.
    static func ask(_ executable: URL, _ arguments: [String], timeout: TimeInterval = 10) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        // Both streams: some answers arrive on standard error (a signed-out `auth status` does).
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        process.currentDirectoryURL = workingDirectory()
        process.environment = environment(for: executable)
        guard (try? process.run()) != nil else { return nil }

        let box = ProcessBox(process)
        let watchdog = DispatchWorkItem { box.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationReason == .exit else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func stream(_ request: DiagramRequest) -> AsyncThrowingStream<ClaudeEvent, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            let stdin = Pipe()
            let stdout = Pipe()
            process.executableURL = request.executable
            process.arguments = arguments(for: request)
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            process.currentDirectoryURL = workingDirectory()
            process.environment = environment(for: request.executable)

            let box = ProcessBox(process)
            let prompt = DiagramPrompt.user(
                notes: request.notes,
                kind: request.kind,
                previousSource: request.previousSource,
                repairError: request.repairError
            )

            let task = Task.detached {
                do {
                    try box.process.run()
                } catch {
                    continuation.finish(throwing: ClaudeError.notInstalled)
                    return
                }
                let watchdog = Task.detached {
                    try? await Task.sleep(for: .seconds(timeout(for: request.kind)))
                    box.terminate()
                }
                defer { watchdog.cancel() }

                try? stdin.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                try? stdin.fileHandleForWriting.close()

                var parser = ClaudeStreamParser(field: DiagramPrompt.sourceField(for: request.kind))
                do {
                    for try await line in stdout.fileHandleForReading.bytes.lines {
                        for event in parser.consume(line: line) {
                            continuation.yield(event)
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                box.process.waitUntilExit()

                if Task.isCancelled {
                    continuation.finish(throwing: CancellationError())
                } else if parser.result != nil {
                    continuation.finish()
                } else if let failure = parser.failure {
                    continuation.finish(throwing: failure)
                } else {
                    let status = box.process.terminationStatus
                    continuation.finish(throwing: ClaudeError.failed(
                        status == 15 || box.process.terminationReason == .uncaughtSignal
                            ? "Claude took too long to answer."
                            : "Claude Code stopped without an answer (exit \(status))."
                    ))
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
                box.terminate()
            }
        }
    }

    private static func workingDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Delineate", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func environment(for executable: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        // Drop variables that would make the CLI think it is nested inside another Claude session.
        for key in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION",
                    "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN",
                    "CLAUDE_CODE_CHILD_NOTES_DIR", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_PID", "CLAUDE_EFFORT"] {
            environment.removeValue(forKey: key)
        }
        let extra = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        let current = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = (extra + [current]).joined(separator: ":")
        return environment
    }
}

/// `Process` isn't Sendable; this wrapper only ever starts, waits on, and terminates it.
private nonisolated final class ProcessBox: @unchecked Sendable {
    let process: Process
    init(_ process: Process) { self.process = process }
    func terminate() {
        if process.isRunning { process.terminate() }
    }
}

/// Reads the CLI's `stream-json` lines. Pure, so it can be tested without launching anything.
nonisolated struct ClaudeStreamParser {
    /// The field of the answer that holds the source: `mermaid` for diagrams, `html` for mockups.
    private let field: String
    private var toolInput = ""
    private var lastPartial = ""
    private(set) var result: DiagramResult?
    private(set) var failure: ClaudeError?

    init(field: String = "mermaid") { self.field = field }

    mutating func consume(line: String) -> [ClaudeEvent] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String
        else { return [] }

        switch type {
        case "stream_event":
            guard let event = object["event"] as? [String: Any], let kind = event["type"] as? String else { return [] }
            if kind == "content_block_start" {
                toolInput = ""
                return []
            }
            guard kind == "content_block_delta",
                  let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "input_json_delta",
                  let chunk = delta["partial_json"] as? String
            else { return [] }
            toolInput += chunk
            guard let partial = PartialJSON.string(field: field, in: toolInput), partial != lastPartial else { return [] }
            lastPartial = partial
            return [.partial(partial)]

        case "result":
            if object["is_error"] as? Bool == true {
                let message = (object["result"] as? String) ?? "Claude Code reported an error."
                let lowered = message.lowercased()
                let authProblem = ["authenticate", "auth login", "not logged in", "/login", "invalid api key"]
                    .contains { lowered.contains($0) }
                failure = authProblem ? .notSignedIn : .failed(message)
                return []
            }
            guard let output = object["structured_output"] as? [String: Any],
                  let source = output[field] as? String,
                  !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                failure = .failed("Claude answered without a diagram.")
                return []
            }
            let finished = DiagramResult(
                diagramType: (output["diagramType"] as? String) ?? "",
                title: (output["title"] as? String) ?? "",
                source: source,
                links: (output["lines"] as? [[String: Any]] ?? []).compactMap { entry in
                    guard let line = entry["line"] as? Int, let label = entry["label"] as? String, line > 0 else { return nil }
                    return Rendition.Link(line: line, label: label)
                }
            )
            result = finished
            return [.finished(finished)]

        default:
            return []
        }
    }
}

nonisolated enum PartialJSON {
    /// Pulls a string field out of JSON that is still being written. While the string is
    /// unfinished the value is cut at its last complete line, so callers never see half a line.
    static func string(field: String, in json: String) -> String? {
        guard let keyRange = json.range(of: "\"\(field)\"") else { return nil }
        var index = keyRange.upperBound
        while index < json.endIndex, json[index] == " " || json[index] == ":" || json[index] == "\n" {
            index = json.index(after: index)
        }
        guard index < json.endIndex, json[index] == "\"" else { return nil }
        index = json.index(after: index)

        var value = ""
        var closed = false
        scan: while index < json.endIndex {
            let character = json[index]
            index = json.index(after: index)
            switch character {
            case "\"":
                closed = true
                break scan
            case "\\":
                guard index < json.endIndex else { break scan } // escape still arriving
                let escaped = json[index]
                index = json.index(after: index)
                switch escaped {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "r": break
                case "b", "f": break
                case "u":
                    guard let end = json.index(index, offsetBy: 4, limitedBy: json.endIndex) else { break scan }
                    if let code = UInt32(json[index..<end], radix: 16), let scalar = Unicode.Scalar(code) {
                        value.unicodeScalars.append(scalar)
                    }
                    index = end
                default: value.append(escaped)
                }
            default:
                value.append(character)
            }
        }

        if closed { return value }
        guard let lastBreak = value.lastIndex(of: "\n") else { return nil }
        return String(value[..<lastBreak])
    }
}
