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

