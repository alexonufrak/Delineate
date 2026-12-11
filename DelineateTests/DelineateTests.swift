import Foundation
import Testing
@testable import Delineate

@Suite struct PartialJSONTests {
    @Test func returnsNothingBeforeTheFieldStarts() {
        #expect(PartialJSON.string(field: "mermaid", in: #"{"diagramType": "flowchart", "title": "Si"#) == nil)
    }

    @Test func cutsAnUnfinishedValueAtTheLastCompleteLine() {
        let json = #"{"title": "T", "mermaid": "flowchart TD\n    A[\"Start\"] --> B\n    B --> C{\"Va"#
        #expect(PartialJSON.string(field: "mermaid", in: json) == "flowchart TD\n    A[\"Start\"] --> B")
    }

    @Test func returnsTheWholeValueOnceClosed() {
        let json = #"{"mermaid": "flowchart LR\n    A --> B"}"#
        #expect(PartialJSON.string(field: "mermaid", in: json) == "flowchart LR\n    A --> B")
    }

    @Test func survivesAnEscapeSplitAcrossChunks() {
        #expect(PartialJSON.string(field: "mermaid", in: #"{"mermaid": "graph TD\n    A --> B\"#) == "graph TD")
    }

    @Test func decodesUnicodeEscapes() {
        #expect(PartialJSON.string(field: "mermaid", in: #"{"mermaid": "A[été]"}"#) == "A[été]")
    }
}

@Suite struct ClaudeStreamParserTests {
    private func delta(_ chunk: String) -> String {
        let event: [String: Any] = [
            "type": "stream_event",
            "event": ["type": "content_block_delta", "delta": ["type": "input_json_delta", "partial_json": chunk]],
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: event), as: UTF8.self)
    }

    @Test func streamsPartialSourceLineByLine() {
        var parser = ClaudeStreamParser()
        #expect(parser.consume(line: delta(#"{"diagramType": "flowchart", "title": "Signup", "mermaid": "flowchart TD\n"#)) == [.partial("flowchart TD")])
        #expect(parser.consume(line: delta("    A --> ")).isEmpty) // same complete lines as before
        #expect(parser.consume(line: delta(#"B\n    B --> C"#)) == [.partial("flowchart TD\n    A --> B")])
    }

    @Test func readsTheStructuredResult() {
        var parser = ClaudeStreamParser()
        let line = #"{"type":"result","is_error":false,"structured_output":{"diagramType":"flowchart","title":"Signup","mermaid":"flowchart TD\n A-->B"}}"#
        let expected = DiagramResult(diagramType: "flowchart", title: "Signup", source: "flowchart TD\n A-->B")
        #expect(parser.consume(line: line) == [.finished(expected)])
        #expect(parser.result == expected)
        #expect(parser.failure == nil)
    }

    @Test func recognisesASignInProblem() {
        var parser = ClaudeStreamParser()
        let line = #"{"type":"result","is_error":true,"result":"Failed to authenticate: run `claude auth login`"}"#
        #expect(parser.consume(line: line).isEmpty)
        #expect(parser.failure == .notSignedIn)
    }

    @Test func reportsOtherFailuresVerbatim() {
        var parser = ClaudeStreamParser()
        _ = parser.consume(line: #"{"type":"result","is_error":true,"result":"Usage limit reached"}"#)
        #expect(parser.failure == .failed("Usage limit reached"))
    }

    @Test func ignoresNoise() {
        var parser = ClaudeStreamParser()
        #expect(parser.consume(line: "not json").isEmpty)
        #expect(parser.consume(line: #"{"type":"system","subtype":"init"}"#).isEmpty)
    }
}

@Suite struct DiagramPromptTests {
    @Test func namesTheRequestedType() {
        let prompt = DiagramPrompt.user(notes: "a then b", kind: .sequence, previousSource: nil, repairError: nil)
        #expect(prompt.contains("Requested type: sequenceDiagram"))
        #expect(prompt.contains("<notes>\n1| a then b\n</notes>"))
        #expect(!prompt.contains("<previous>"))
    }

    @Test func includesThePreviousDiagramAndRepairError() {
        let prompt = DiagramPrompt.user(notes: "x", kind: .auto, previousSource: "flowchart TD\nA-->B", repairError: "Parse error on line 2")
        #expect(prompt.contains("Requested type: auto"))
        #expect(prompt.contains("<previous>\nflowchart TD\nA-->B\n</previous>"))
        #expect(prompt.contains("Parse error on line 2"))
    }

    @Test func schemaIsValidJSON() throws {
        let object = try JSONSerialization.jsonObject(with: Data(DiagramPrompt.schema.utf8)) as? [String: Any]
        #expect((object?["required"] as? [String]) == ["diagramType", "title", "mermaid", "lines"])
    }

    @Test func numbersEveryLineIncludingBlankOnes() {
        #expect(DiagramPrompt.numbered("a\n\n  - b") == "1| a\n2| \n3|   - b")
        let mockup = DiagramPrompt.user(notes: "a\nb", kind: .wireframe, previousSource: nil, repairError: nil)
        #expect(mockup.contains("<notes>\na\nb\n</notes>"))
    }
}

@MainActor
@Suite struct ProjectStoreTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("DelineateTests-\(UUID().uuidString)")
    }

    @Test func projectsSurviveAReload() {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore(directory: directory)
        let project = store.create(name: "Signup")
        let block = Block(
            x: 10, y: 20, text: "a then b", panels: [Panel(kind: .state), Panel(kind: .auto)],
            renditions: ["state": Rendition(title: "States", source: "stateDiagram-v2", digest: Block.digest(text: "a then b"))]
        )
        store.update(project.id) { $0.blocks.append(block) }
        store.flush()

        let reloaded = ProjectStore(directory: directory)
        #expect(reloaded.projects.count == 1)
        #expect(reloaded.projects.first?.name == "Signup")
        #expect(reloaded.projects.first?.blocks == [block])
    }

    @Test func deletingRemovesTheFile() {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ProjectStore(directory: directory)
        let project = store.create(name: "Gone")
        store.delete(project.id)

        #expect(store.projects.isEmpty)
        #expect(ProjectStore(directory: directory).projects.isEmpty)
    }

    @Test func aRenditionIsCurrentOnlyForTheTextItWasDrawnFrom() {
        var block = Block(x: 0, y: 0, text: "a then b")
        #expect(!block.isCurrent(.auto))
        block.renditions["auto"] = Rendition(title: "T", source: "flowchart TD", digest: Block.digest(text: "a then b"))
        #expect(block.isCurrent(.auto))
        #expect(!block.isCurrent(.sequence))
        block.text = "a then b then c"
        #expect(!block.isCurrent(.auto))
        block.text = "  a then b\n"
        #expect(block.isCurrent(.auto))
    }

    @Test func readsProjectsSavedBeforeMultipleDiagrams() throws {
        let json = """
        {"id":"7B0B6E0E-6C55-4C0B-9E0A-3D1E9B7C2A11","x":4,"y":8,"html":"<ul><li>a</li></ul>","text":"- a then b",
         "kind":"sequence","title":"Old","source":"sequenceDiagram","inputDigest":"abc"}
        """
        let block = try JSONDecoder().decode(Block.self, from: Data(json.utf8))
        #expect(block.panels.map(\.kind) == [.sequence])
        #expect(block.rendition(.sequence)?.source == "sequenceDiagram")
        #expect(block.rendition(.sequence)?.title == "Old")
        #expect(block.isCurrent(.sequence))

        let saved = try JSONDecoder().decode(Block.self, from: JSONEncoder().encode(block))
        #expect(saved == block)
    }
}

@Suite struct MockupTests {
    @Test func mockupsAreAskedForByLevelNotAsADiagramType() {
        let prompt = DiagramPrompt.user(notes: "a sign in screen", kind: .lofi, previousSource: "<!doctype html>", repairError: nil)
        #expect(prompt.contains("Requested level: lofi"))
        #expect(prompt.contains("Previous prototype:"))
        #expect(!prompt.contains("Requested type"))
    }

    @Test func mockupsUseTheirOwnPromptAndSchema() throws {
        #expect(DiagramPrompt.system(for: .hifi) == MockupPrompt.system)
        #expect(DiagramPrompt.system(for: .flowchart) == DiagramPrompt.system)
        let schema = try JSONSerialization.jsonObject(with: Data(DiagramPrompt.schema(for: .wireframe).utf8)) as? [String: Any]
        #expect((schema?["required"] as? [String]) == ["title", "html"])
    }

    @Test func parserReadsTheHTMLField() {
        var parser = ClaudeStreamParser(field: "html")
        let events = parser.consume(line: #"{"type":"result","is_error":false,"structured_output":{"title":"Sign In","html":"<!doctype html><html></html>"}}"#)
        #expect(events == [.finished(DiagramResult(diagramType: "", title: "Sign In", source: "<!doctype html><html></html>"))])
    }

    @Test func autoNeverMeansAMockup() {
        #expect(DiagramKind.diagrams.contains(.auto))
        #expect(DiagramKind.mockups == [.wireframe, .lofi, .hifi])
        #expect(DiagramKind.diagrams.allSatisfy { !$0.isMockup })
    }

    @Test func aMockupRenditionIsCachedAgainstTheText() {
        var block = Block(x: 0, y: 0, text: "a sign in screen")
        block.renditions[DiagramKind.hifi.rawValue] = Rendition(title: "Sign In", source: "<!doctype html>", digest: Block.digest(text: "a sign in screen"))
        #expect(block.isCurrent(.hifi))
        #expect(!block.isCurrent(.wireframe))
    }
}

@Suite struct LockingTests {
    @Test func aLockedPanelShowsItsOwnCopyAndKnowsWhenTheTextMovedOn() {
        var block = Block(x: 0, y: 0, text: "one then two")
        let drawn = Rendition(title: "Steps", source: "flowchart TD\nA-->B", digest: Block.digest(text: "one then two"))
        block.renditions[DiagramKind.auto.rawValue] = drawn
        block.panels[0].frozen = drawn

        #expect(block.livePanels.isEmpty)
        #expect(!block.isStale(block.panels[0]))

        block.text = "one then two then three"
        block.renditions[DiagramKind.auto.rawValue] = Rendition(title: "Steps", source: "flowchart TD\nA-->B-->C", digest: Block.digest(text: block.text))
        #expect(block.shown(by: block.panels[0])?.source == "flowchart TD\nA-->B")
        #expect(block.isStale(block.panels[0]))
    }

    @Test func projectsSavedBeforeLockingStillOpen() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"flowchart"}"#
        let panel = try JSONDecoder().decode(Panel.self, from: Data(json.utf8))
        #expect(!panel.isLocked && panel.collapsed == nil)
    }
}

@Suite struct ReadinessTests {
    private let help = """
        Usage: claude [options] [command] [prompt]

        Options:
          --effort <level>                 Effort level
          --fallback-model <model>         Fallback model
          -h, --help                       Display help for command
          --include-partial-messages       Include partial message chunks
          --json-schema <schema>           JSON Schema for structured output
          --model <model>                  Model for the current session
          --no-session-persistence         Disable session persistence
          --output-format <format>         Output format
          -p, --print                      Print response and exit
          --setting-sources <sources>      Setting sources to load
          --strict-mcp-config              Only use MCP servers from --mcp-config
          --system-prompt <prompt>         System prompt to use
          --tools <tools...>               Available tools
          --disable-slash-commands         Disable all skills
          --verbose                        Verbose output
          -v, --version                    Output the version number
        """

    @Test func everyOptionADrawPassesIsRequired() {
        let required = ClaudeRunner.requiredOptions
        #expect(required.allSatisfy { $0.hasPrefix("--") })
        #expect(required.contains("--print") && required.contains("--json-schema") && required.contains("--effort"))
        #expect(Set(required).count == required.count)
    }

    @Test func aCurrentInstallIsMissingNothing() {
        #expect(Readiness.missingOptions(inHelp: help) == [])
    }

    @Test func anOldInstallIsMissingWhatItDoesNotList() {
        let old = help.split(separator: "\n").filter { !$0.contains("--json-schema") && !$0.contains("--effort") }.joined(separator: "\n")
        #expect(Readiness.missingOptions(inHelp: old) == ["--effort", "--json-schema"])
        // `--fallback-model` is not `--model`.
        let noModel = help.split(separator: "\n").filter { !$0.contains("--model <model>") }.joined(separator: "\n")
        #expect(Readiness.missingOptions(inHelp: noModel) == ["--model"])
    }

    @Test func outputThatIsNotAHelpPageDecidesNothing() {
        #expect(Readiness.missingOptions(inHelp: "zsh: bad interpreter: /usr/bin/node") == nil)
        #expect(Readiness.missingOptions(inHelp: "") == nil)
    }

    @Test func readsTheVersionNumber() {
        #expect(Readiness.version(in: "2.1.341 (Claude Code)\n") == "2.1.341")
        #expect(Readiness.version(in: "command not found") == nil)
        #expect(Readiness.version(in: "") == nil)
    }

    @Test func readsSignInFromTheStatusAnswer() {
        #expect(Readiness.signedIn(inStatus: #"{ "loggedIn": true, "authMethod": "claude.ai" }"#) == true)
        #expect(Readiness.signedIn(inStatus: "{\n  \"loggedIn\": false,\n  \"authMethod\": \"none\"\n}\n") == false)
        #expect(Readiness.signedIn(inStatus: "error: unknown command 'status'") == nil)
        #expect(Readiness.signedIn(inStatus: #"{"authMethod": "none"}"#) == nil)
    }

    @Test func namesTheFirstThingToFix() {
        let signedIn = #"{"loggedIn": true}"#
        let signedOut = #"{"loggedIn": false}"#
        let old = help.replacingOccurrences(of: "--json-schema", with: "--schema")

        #expect(Readiness.evaluate(path: nil, help: help, versionOutput: "2.1.341", status: signedIn).problem == .notInstalled)
        #expect(Readiness.evaluate(path: "/x/claude", help: old, versionOutput: "1.0.24", status: signedOut).problem == .outdated)
        #expect(Readiness.evaluate(path: "/x/claude", help: help, versionOutput: "2.1.341", status: signedOut).problem == .notSignedIn)

        let ready = Readiness.evaluate(path: "/x/claude", help: help, versionOutput: "2.1.341 (Claude Code)", status: signedIn)
        #expect(ready.problem == nil)
        #expect(ready.version == "2.1.341")
        #expect(ready.lines.map(\.state) == [.passed, .passed, .passed])
    }

    @Test func anInstallThatDoesNotAnswerIsNotCalledBroken() {
        let silent = Readiness.evaluate(path: "/x/claude", help: nil, versionOutput: nil, status: nil)
        #expect(silent.problem == nil)
        #expect(silent.lines.map(\.state) == [.passed, .unknown, .unknown])
        #expect(Readiness().lines.map(\.state) == [.failed, .unknown, .unknown])
    }
}

/// What a staged check finds, changeable between checks.
private nonisolated final class Staged<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
@Suite struct SetupCardTests {
    private static let fine = Readiness(path: "/x/claude", version: "2.1.341", missingOptions: [], signedIn: true)
    private static let signedOut = Readiness(path: "/x/claude", version: "2.1.341", missingOptions: [], signedIn: false)

    /// A model on its own store and settings, whose readiness check answers from `answer`.
    private func model(finding first: Readiness) -> (AppModel, Staged<Readiness>) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DelineateTests-\(UUID().uuidString)")
        let suite = "DelineateTests-\(UUID().uuidString)"
        let answer = Staged(first)
        let model = AppModel(
            store: ProjectStore(directory: directory),
            settings: AppSettings(defaults: UserDefaults(suiteName: suite)!),
            probe: { _ in answer.value }
        )
        return (model, answer)
    }

    @Test func aProblemAtLaunchShowsTheCard() async {
        let (model, _) = model(finding: Readiness())
        #expect(model.readiness == nil && model.setup == nil)
        await model.readinessCheck?.value
        #expect(model.setup == .problem(.notInstalled))
        #expect(!model.checkingReadiness)
    }

    @Test func aMacThatIsReadyShowsNothing() async {
        let (model, _) = model(finding: Self.fine)
        await model.readinessCheck?.value
        #expect(model.setup == nil && model.notice == nil)
        #expect(model.readiness == Self.fine)
    }

    @Test func aDismissedCardStaysAwayUntilItIsAskedBack() async {
        let (model, _) = model(finding: Self.signedOut)
        await model.readinessCheck?.value
        model.dismissSetup()
        #expect(model.setup == nil)

        model.checkReadiness()
        await model.readinessCheck?.value
        #expect(model.setup == nil)
        #expect(model.readiness?.problem == .notSignedIn)

        // What a failed draw does.
        model.checkReadiness(reopening: true, otherwise: "Claude Code isn't signed in.")
        await model.readinessCheck?.value
        #expect(model.setup == .problem(.notSignedIn))
        #expect(model.notice == nil)
    }

    @Test func fixingTheProblemIsAcknowledgedThenTheCardLeaves() async throws {
        let (model, answer) = model(finding: Self.signedOut)
        await model.readinessCheck?.value
        answer.value = Self.fine
        model.checkReadiness()
        await model.readinessCheck?.value
        #expect(model.setup == .ready)
        try await Task.sleep(for: .milliseconds(1700))
        #expect(model.setup == nil)
    }

    @Test func aFailureTheCheckCannotSeeGoesToTheBanner() async {
        let (model, _) = model(finding: Self.fine)
        await model.readinessCheck?.value
        model.checkReadiness(reopening: true, otherwise: "Claude Code isn't signed in.")
        await model.readinessCheck?.value
        #expect(model.setup == nil)
        #expect(model.notice == "Claude Code isn't signed in.")
    }
}

@Suite struct UpdateCheckTests {
    private func answer(_ json: String) -> AppUpdate? { UpdateCheck.release(in: Data(json.utf8)) }

    @Test func readsTheReleaseGitHubDescribes() {
        let update = answer(#"{"tag_name": "v1.2.0", "name": "Delineate 1.2.0", "draft": false, "prerelease": false, "html_url": "https://example.com/elsewhere"}"#)
        #expect(update?.version == "1.2.0")
        // The page is built from the tag, never taken from the answer.
        #expect(update?.page.absoluteString == "https://github.com/alexonufrak/Delineate/releases/tag/v1.2.0")
        #expect(answer(#"{"tag_name": "2.0"}"#)?.version == "2.0")
    }

    @Test func anAnswerThatIsNotAPublishedVersionSaysNothing() {
        #expect(answer(#"{"message": "API rate limit exceeded", "documentation_url": "https://docs.github.com"}"#) == nil)
        #expect(answer(#"{"tag_name": "v1.2.0", "draft": true}"#) == nil)
        #expect(answer(#"{"tag_name": "v1.2.0", "prerelease": true}"#) == nil)
        #expect(answer(#"{"tag_name": "v1.2.0-beta.1"}"#) == nil)
        #expect(answer(#"{"tag_name": "nightly"}"#) == nil)
        #expect(answer(#"{"tag_name": "v1..2"}"#) == nil)
        #expect(answer(#"{"tag_name": "v1.2/../../evil"}"#) == nil)
        #expect(answer("<html>Service unavailable</html>") == nil)
        #expect(answer("") == nil)
    }

    @Test func versionsAreComparedByNumberNotByLetter() {
        #expect(UpdateCheck.isNewer("1.10.0", than: "1.9.0"))
        #expect(UpdateCheck.isNewer("1.0.1", than: "1.0"))
        #expect(UpdateCheck.isNewer("2", than: "1.9.9"))
        #expect(!UpdateCheck.isNewer("1.0", than: "1.0.0"))
        #expect(!UpdateCheck.isNewer("1.0.0", than: "1.0.0"))
        #expect(!UpdateCheck.isNewer("1.9.0", than: "1.10.0"))
        #expect(!UpdateCheck.isNewer("latest", than: "1.0.0"))
        #expect(!UpdateCheck.isNewer("2.0.0", than: "dev"))
    }
}

@MainActor
@Suite struct UpdateNoticeTests {
    private static func release(_ version: String) -> AppUpdate {
        AppUpdate(version: version, page: URL(string: "https://github.com/alexonufrak/Delineate/releases/tag/v\(version)")!)
    }

    /// A model at version 1.0.0 on its own store and settings, whose update check answers from
    /// `published` and counts how often it was asked.
    private func model(published first: AppUpdate?) -> (AppModel, Staged<AppUpdate?>, Staged<Int>) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DelineateTests-\(UUID().uuidString)")
        let suite = "DelineateTests-\(UUID().uuidString)"
        let published = Staged(first)
        let asked = Staged(0)
        let model = AppModel(
            store: ProjectStore(directory: directory),
            settings: AppSettings(defaults: UserDefaults(suiteName: suite)!),
            probe: { _ in Readiness(path: "/x/claude", version: "2.1.341", missingOptions: [], signedIn: true) },
            version: "1.0.0",
            releases: {
                asked.value += 1
                return published.value
            }
        )
        return (model, published, asked)
    }

    @Test func aModelNeverAsksByItself() async {
        let (model, _, asked) = model(published: Self.release("1.1.0"))
        await model.readinessCheck?.value
        #expect(asked.value == 0 && model.updateCheck == nil)
        #expect(model.update == nil && model.latestRelease == nil)
    }

    @Test func aNewerVersionIsPointedOut() async {
        let (model, _, _) = model(published: Self.release("1.1.0"))
        model.checkForUpdate()
        #expect(model.checkingForUpdate)
        await model.updateCheck?.value
        #expect(!model.checkingForUpdate && !model.updateCheckFailed)
        #expect(model.update?.version == "1.1.0")
        #expect(model.updateNotice == model.update)
    }

    @Test func theSameOrAnOlderVersionSaysNothing() async {
        let (model, published, _) = model(published: Self.release("1.0.0"))
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        #expect(model.latestRelease?.version == "1.0.0")
        #expect(model.update == nil && model.updateNotice == nil)

        published.value = Self.release("0.9.0")
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        #expect(model.update == nil)
    }

    @Test func aVersionWavedAwayStaysQuietUntilTheOneAfter() async {
        let (model, published, _) = model(published: Self.release("1.1.0"))
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        model.skipUpdate()
        #expect(model.settings.skippedUpdate == "1.1.0")
        // Settings still offers it; the sidebar no longer brings it up.
        #expect(model.update?.version == "1.1.0" && model.updateNotice == nil)

        published.value = Self.release("1.2.0")
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        #expect(model.updateNotice?.version == "1.2.0")
    }

    @Test func aCheckThatGetsNoAnswerKeepsWhatWasKnown() async {
        let (model, published, _) = model(published: Self.release("1.1.0"))
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value

        published.value = nil
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        #expect(model.updateCheckFailed)
        #expect(model.update?.version == "1.1.0")

        published.value = Self.release("1.1.0")
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        #expect(!model.updateCheckFailed)
    }

    @Test func unpromptedChecksAreADayApartAndSoonerAfterNoAnswer() async {
        let (model, published, asked) = model(published: Self.release("1.0.0"))
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func ask(after hours: Double) async {
            model.checkForUpdate(now: start.addingTimeInterval(hours * 3600))
            await model.updateCheck?.value
        }

        await ask(after: 0)
        await ask(after: 2)
        await ask(after: 23.9)
        #expect(asked.value == 1)
        await ask(after: 24.1)
        #expect(asked.value == 2)

        // No answer this time, so the next try comes after an hour instead of a day.
        published.value = nil
        await ask(after: 49)
        #expect(asked.value == 3 && model.updateCheckFailed)
        await ask(after: 49.5)
        #expect(asked.value == 3)
        await ask(after: 50.1)
        #expect(asked.value == 4)
    }

    @Test func turnedOffNothingIsAskedUnlessThePersonAsks() async {
        let (model, _, asked) = model(published: Self.release("1.1.0"))
        model.settings.checksForUpdates = false
        model.checkForUpdate()
        #expect(asked.value == 0 && model.updateCheck == nil && !model.checkingForUpdate)

        model.checkForUpdate(manual: true)
        await model.updateCheck?.value
        #expect(asked.value == 1 && model.update?.version == "1.1.0")
    }
}
