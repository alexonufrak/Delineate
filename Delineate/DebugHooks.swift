import AppKit
import SwiftUI
import WebKit

/// Environment-driven hooks for exercising the real app end to end from a script.
///   DELINEATE_DATA_DIR         keep projects somewhere other than Application Support
///   DELINEATE_DEMO_HTML        after launch, type this into a new input as a person would
///   DELINEATE_SNAPSHOT         write a PNG of the canvas, plus a .json status file, to this path
///   DELINEATE_SNAPSHOT_AFTER   seconds to wait before the snapshot (default 4)
///   DELINEATE_FIT              zoom to fit before the snapshot
///   DELINEATE_PAN              at actual size, pan sideways by this many points before the snapshot
///   DELINEATE_MOTION           "tuck:260" or "open:260": capture the stack animation part-way through
///   DELINEATE_APPEARANCE       "dark" or "light"
///   DELINEATE_SCRIPT           run the scripted editing scenario and write its checks to this path
///   DELINEATE_JS               run this script in the canvas before the snapshot; what it returns is the report's "js"
///   DELINEATE_RETURN           press Return this many times at the end of the first input and report the caret
///   DELINEATE_SHOW             "x,y,width,height": show the window there above other apps, without taking the keyboard
///   DELINEATE_READINESS        "notInstalled", "outdated", "notSignedIn" or "ready": stage what the
///                              readiness check finds, to look at the setup card on a Mac that is fine
///   DELINEATE_READINESS_THEN   stage this answer instead, half a second before the snapshot
///   DELINEATE_UPDATE           a version such as "9.0.0": stage it as the newest published version, to
///                              look at the update notice. "none" stages a check that gets no answer
///   DELINEATE_UPDATE_THEN      stage this answer instead, half a second before the snapshot
///   DELINEATE_QUIT             quit after the snapshot
enum DebugHooks {
    static func canvasDidLoad(_ model: AppModel) {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let appearance = environment["DELINEATE_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        if let staged = environment["DELINEATE_READINESS"].flatMap(stagedReadiness) {
            model.probe = { _ in staged }
            model.checkReadiness(reopening: true)
        }
        if let staged = environment["DELINEATE_UPDATE"] {
            let release = stagedRelease(staged)
            model.releases = { release }
            model.checkForUpdate(manual: true)
        }
        if let output = environment["DELINEATE_SCRIPT"], !output.isEmpty {
            Task { await runScript(model, output: output) }
            return
        }
        if let html = environment["DELINEATE_DEMO_HTML"], !html.isEmpty, let projectID = model.selectedProjectID {
            let block = Block(x: 0, y: 0)
            model.store.update(projectID) { $0.blocks = [block]; $0.view = nil }
            model.selectedProjectID = nil
            model.selectedProjectID = projectID
            model.canvas.send("simulateTyping", ["id": block.id.uuidString, "html": html])
        }
        guard let path = environment["DELINEATE_SNAPSHOT"], !path.isEmpty else { return }
        let delay = Double(environment["DELINEATE_SNAPSHOT_AFTER"] ?? "") ?? 4
        // "x,y,width,height": put the window there, above other apps, without taking the keyboard,
        // so the real screen can be captured while someone is working in another window.
        if let frame = environment["DELINEATE_SHOW"]?.split(separator: ",").compactMap({ Double($0) }), frame.count == 4,
           let window = model.canvas.webView.window {
            window.level = .floating
            window.setFrame(NSRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]), display: true)
            window.orderFrontRegardless()
        }
        Task {
            try? await Task.sleep(for: .seconds(delay))
            if environment["DELINEATE_DEMO_HTML"] != nil || environment["DELINEATE_FIT"] != nil { model.zoom("fit") }
            if let pan = Double(environment["DELINEATE_PAN"] ?? "") {
                model.zoom("actual")
                try? await Task.sleep(for: .milliseconds(500))
                _ = await model.canvas.call("window.Delineate.debugPan(dx, 0)", arguments: ["dx": pan])
            }
            try? await Task.sleep(for: .milliseconds(600))
            // "tuck:260" or "open:260": stack or open the first input's diagrams and capture
            // that many milliseconds into the animation.
            if let motion = environment["DELINEATE_MOTION"]?.split(separator: ":"), motion.count == 2,
               let wait = Int(motion[1]), let first = model.selectedProject?.blocks.first {
                if motion[0] == "wave" {
                    // Play the completion wave on the last diagram of the first input, and also
                    // draw one frame of it to a file, laid over the canvas the way the app shows it.
                    let bounds = model.canvas.webView.bounds
                    let panelID = first.panels.last?.id.uuidString ?? ""
                    model.sendWave(onPanel: panelID)
                    let frame = await model.canvas.call("return window.Delineate.cardFrame(id)", arguments: ["id": panelID])
                    if let card = CompletionWave.Card(frame),
                       let image = try? await model.canvas.webView.takeSnapshot(configuration: nil) {
                        let still = CompletionWave(image: image, card: card, started: .now)
                        let picture = ZStack {
                            Image(nsImage: image).resizable().frame(width: bounds.width, height: bounds.height)
                            CompletionWaveFrame(wave: still, size: bounds.size, elapsed: Double(wait) / 1000)
                        }
                        let renderer = ImageRenderer(content: picture)
                        renderer.scale = 2
                        if let cg = renderer.cgImage {
                            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
                                .write(to: URL(fileURLWithPath: path + ".wave.png"))
                        }
                    }
                } else if motion[0] == "building" {
                    // Show every diagram of the first input as being worked on.
                    for panel in first.panels { model.canvas.send("setStatus", ["panel": panel.id.uuidString, "status": "working"]) }
                } else {
                    model.canvas.send("collapseAll", ["id": first.id.uuidString, "collapsed": motion[0] == "tuck"])
                }
                try? await Task.sleep(for: .milliseconds(wait))
            }
            var scriptResult: Any = ""
            if let script = environment["DELINEATE_JS"], !script.isEmpty {
                scriptResult = await model.canvas.call(script) ?? ""
            }
            var returnProbe: Any = [:]
            if let times = Int(environment["DELINEATE_RETURN"] ?? ""), let first = model.selectedProject?.blocks.first {
                returnProbe = await model.canvas.call("return await window.Delineate.pressReturn(id, times)",
                                                      arguments: ["id": first.id.uuidString, "times": times]) ?? [:]
                try? await Task.sleep(for: .milliseconds(120))
            }
            var sidebarAt: [String: Double] = [:]
            if environment["DELINEATE_SIDEBAR_TEST"] != nil {
                // Drive the sidebar width the way its resize handle does, and see what the canvas is told.
                let saved = model.settings.sidebarWidth
                for width in [200.0, 320.0] {
                    model.settings.sidebarWidth = width
                    try? await Task.sleep(for: .milliseconds(700))
                    sidebarAt["\(Int(width))"] = model.sidebarInset
                }
                model.settings.sidebarWidth = saved
                try? await Task.sleep(for: .milliseconds(500))
            }
            if environment["DELINEATE_SETTINGS"] != nil {
                model.showingSettings = true
                try? await Task.sleep(for: .milliseconds(900))
            }
            if let staged = environment["DELINEATE_READINESS_THEN"].flatMap(stagedReadiness) {
                model.probe = { _ in staged }
                model.checkReadiness()
                try? await Task.sleep(for: .milliseconds(500))
            }
            if let staged = environment["DELINEATE_UPDATE_THEN"] {
                let release = stagedRelease(staged)
                model.releases = { release }
                model.checkForUpdate(manual: true)
                try? await Task.sleep(for: .milliseconds(500))
            }
            if let windowPath = environment["DELINEATE_WINDOW_SHOT"], let view = model.canvas.webView.window?.contentView,
               let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: windowPath))
            }
            await snapshot(model.canvas.webView, to: path)
            let report: [String: Any] = [
                "canvas": await model.canvas.call("return window.Delineate.debugState()") ?? [:],
                "notice": model.notice ?? "",
                "setup": setupName(model.setup),
                "readiness": [
                    "path": model.readiness?.path ?? "",
                    "version": model.readiness?.version ?? "",
                    "problem": model.readiness?.problem?.name ?? "",
                ],
                "update": [
                    "running": model.version,
                    "available": model.update?.version ?? "",
                    "noticed": model.updateNotice?.version ?? "",
                    "unanswered": model.updateCheckFailed,
                ],
                "return": returnProbe,
                "js": scriptResult,
                "webview": NSStringFromRect(model.canvas.webView.convert(model.canvas.webView.bounds, to: nil)),
                "window": NSStringFromRect(model.canvas.webView.window?.frame ?? .zero),
                "sidebarInset": model.sidebarInset,
                "sidebarAt": sidebarAt,
                "waveShowing": model.wave != nil,
                "blocks": (model.selectedProject?.blocks ?? []).map { block in
                    ["text": block.text, "settled": model.isSettled(block.id),
                     "panels": block.panels.map { panel in
                         ["kind": panel.kind.rawValue, "title": block.rendition(panel.kind)?.title ?? "",
                          "source": block.rendition(panel.kind)?.source ?? "",
                          "error": model.statuses[DrawKey(block: block.id, kind: panel.kind)]?.message ?? ""]
                     }] as [String: Any]
                },
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
                try? data.write(to: URL(fileURLWithPath: path + ".json"))
            }
            if environment["DELINEATE_QUIT"] != nil { NSApp.terminate(nil) }
        }
        #endif
    }

    #if DEBUG
    /// An answer for the readiness check, by name.
    private static func stagedReadiness(_ name: String) -> Readiness? {
        let fine = Readiness(path: "/opt/homebrew/bin/claude", version: "2.1.341", missingOptions: [], signedIn: true)
        switch name {
        case "notInstalled": return Readiness()
        case "outdated": return Readiness(path: fine.path, version: "1.0.24", missingOptions: ["--json-schema"], signedIn: true)
        case "notSignedIn": return Readiness(path: fine.path, version: fine.version, missingOptions: [], signedIn: false)
        case "ready": return fine
        default: return nil
        }
    }

    /// What GitHub would say if this were the newest published version, read the way a real
    /// answer is.
    private static func stagedRelease(_ version: String) -> AppUpdate? {
        UpdateCheck.release(in: Data(#"{"tag_name": "v\#(version)"}"#.utf8))
    }

    private static func setupName(_ setup: SetupState?) -> String {
        switch setup {
        case .problem(let problem): problem.name
        case .ready: "ready"
        case nil: ""
        }
    }

    private static func snapshot(_ webView: WKWebView, to path: String) async {
        guard let image = try? await webView.takeSnapshot(configuration: nil),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    /// Drives the real app through the paths a person takes, calling Claude for real, and
    /// records whether each one ended in the right state.
    private static func runScript(_ model: AppModel, output: String) async {
        var checks: [[String: Any]] = []
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            checks.append(["name": name, "pass": pass, "detail": detail])
        }
        func finish() {
            if let data = try? JSONSerialization.data(withJSONObject: ["checks": checks], options: [.prettyPrinted]) {
                try? data.write(to: URL(fileURLWithPath: output))
            }
            NSApp.terminate(nil)
        }
        func block(_ id: UUID) -> Block? {
            model.store.projects.flatMap(\.blocks).first { $0.id == id }
        }
        func pause(_ seconds: Double) async {
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
        }
        func type(_ id: UUID, _ html: String) {
            model.canvas.send("simulateTyping", ["id": id.uuidString, "html": html])
        }
        func press(_ id: UUID, _ key: String, line: Int, shift: Bool = false) {
            model.canvas.send("simulateKey", ["id": id.uuidString, "key": key, "line": line, "shift": shift])
        }
        /// Waits until nothing is drawing and every diagram of the block matches its current text.
        func settle(_ id: UUID, timeout: Double = 60) async -> Bool {
            let start = Date()
            while Date().timeIntervalSince(start) < timeout {
                await pause(0.25)
                guard let current = block(id), model.isSettled(id) else { continue }
                if current.panels.allSatisfy({ current.isCurrent($0.kind) }) { return true }
            }
            return false
        }
        func newInput(expecting count: Int) async -> UUID? {
            model.newInput()
            for _ in 0..<20 {
                await pause(0.15)
                if let blocks = model.selectedProject?.blocks, blocks.count == count { return blocks.last?.id }
            }
            return nil
        }
        func shown(_ id: UUID) async -> [String: Any] {
            let state = await model.canvas.call("return window.Delineate.debugState()") as? [String: Any] ?? [:]
            return (state["blocks"] as? [[String: Any]])?.first { $0["id"] as? String == id.uuidString } ?? [:]
        }
        func panels(_ id: UUID) async -> [[String: Any]] { await shown(id)["panels"] as? [[String: Any]] ?? [] }
        func source(_ id: UUID, _ kind: DiagramKind) -> String { block(id)?.rendition(kind)?.source ?? "" }

        // 1. A new input on an empty canvas appears where it can be seen.
        model.newProject()
        guard let projectID = model.selectedProjectID else { return finish() }
        await pause(0.6)
        guard let first = await newInput(expecting: 1) else {
            check("new input on an empty canvas", false, "no block was created")
            return finish()
        }
        await pause(0.5)
        let placed = await shown(first)
        let left = placed["left"] as? Double ?? -1
        let top = placed["top"] as? Double ?? -1
        let canvasState = await model.canvas.call("return window.Delineate.debugState()") as? [String: Any] ?? [:]
        let inset = canvasState["inset"] as? Double ?? 0
        check("new input on an empty canvas is on screen, clear of the sidebar",
              left >= inset + 16 && top >= 52 && inset > 100, "left \(left), top \(top), sidebar \(inset)")

        // 2. The outline editor: Tab indents any line without turning it into a bullet.
        type(first, "<p data-level=\"0\">refund request</p><p data-level=\"0\">customer asks for a refund</p><p data-level=\"0\" data-kind=\"bullet\">check the order date</p>")
        await pause(0.3)
        press(first, "Tab", line: 1)
        press(first, "Tab", line: 2)
        press(first, "Tab", line: 2)
        press(first, "Tab", line: 2, shift: true)
        await pause(0.5)
        let lines = await shown(first)["lines"] as? [[String: Any]] ?? []
        let levels = lines.map { $0["level"] as? Int ?? -1 }
        let kinds = lines.map { $0["kind"] as? String ?? "" }
        check("Tab indents plain and bulleted lines, Shift-Tab outdents",
              levels == [0, 1, 1] && kinds == ["plain", "plain", "bullet"], "levels \(levels), kinds \(kinds)")
        check("the outline Claude reads keeps the indentation",
              block(first)?.text == "refund request\n  customer asks for a refund\n  - check the order date",
              (block(first)?.text ?? "").replacingOccurrences(of: "\n", with: " / "))

        // 3. First drawing.
        let base = "refund request<ul><li>customer asks for a refund</li><li>if the order is older than 30 days, deny it</li><li>otherwise refund in full</li>"
        type(first, base + "</ul>")
        let drewFirst = await settle(first)
        let firstSource = source(first, .auto)
        check("first drawing", drewFirst, firstSource.split(separator: "\n").first.map(String.init) ?? "")

        // 4. An edit, then another edit that lands while Claude is still answering the first.
        type(first, base + "<li>then email the customer</li></ul>")
        await pause(2.4)
        let edited = base + "<li>then email the customer</li><li>escalate to a manager if they complain</li></ul>"
        type(first, edited)
        let redrew = await settle(first)
        let editedSource = source(first, .auto)
        check("edit during a run ends on the latest text", redrew && editedSource.lowercased().contains("manager"),
              "changed: \(editedSource != firstSource)")

        // 5. Type a line, let a run start, then delete the line. The reverted text must win.
        type(first, edited.replacingOccurrences(of: "</ul>", with: "<li>zebra crossing review</li></ul>"))
        await pause(1.7)
        type(first, edited)
        await pause(10)
        check("reverting an edit keeps the earlier diagram",
              source(first, .auto) == editedSource && model.isSettled(first),
              "settled \(model.isSettled(first)), zebra: \(source(first, .auto).lowercased().contains("zebra"))")

        // 6. Switching type: a new type is drawn once, and going back and forth after that
        //    never calls Claude again while the text is unchanged.
        guard let panel = block(first)?.panels.first?.id else { return finish() }
        var before = model.requestCount
        model.setKind(.sequence, for: panel, of: first, in: projectID)
        let drewSequence = await settle(first)
        check("a type not drawn yet is drawn once",
              drewSequence && model.requestCount == before + 1 && source(first, .sequence).hasPrefix("sequenceDiagram"),
              "requests +\(model.requestCount - before)")
        before = model.requestCount
        model.setKind(.auto, for: panel, of: first, in: projectID)
        await pause(1.2)
        let backToAuto = await panels(first).first ?? [:]
        model.setKind(.sequence, for: panel, of: first, in: projectID)
        await pause(1.2)
        let backToSequence = await panels(first).first ?? [:]
        check("switching between drawn types does not redraw",
              model.requestCount == before && model.isSettled(first)
                && backToAuto["drawn"] as? Bool == true && (backToAuto["label"] as? String ?? "").hasPrefix("Auto")
                && backToSequence["drawn"] as? Bool == true && backToSequence["label"] as? String == "Sequence",
              "requests +\(model.requestCount - before), labels \(backToAuto["label"] ?? "?") then \(backToSequence["label"] ?? "?")")

        // 7. A second diagram from the same text, then an edit that must update both.
        before = model.requestCount
        model.addPanel(.auto, to: first, in: projectID)
        await pause(1.2)
        var both = await panels(first)
        check("a second diagram reuses what is already drawn",
              both.count == 2 && both.allSatisfy { $0["drawn"] as? Bool == true } && model.requestCount == before,
              "\(both.count) panels, requests +\(model.requestCount - before)")
        type(first, edited.replacingOccurrences(of: "</ul>", with: "<li>finally close the ticket</li></ul>"))
        let bothRedrew = await settle(first)
        both = await panels(first)
        check("an edit redraws every diagram of the input",
              bothRedrew && model.requestCount == before + 2
                && source(first, .auto).lowercased().contains("ticket") && source(first, .sequence).lowercased().contains("ticket")
                && both.allSatisfy { $0["drawn"] as? Bool == true && $0["status"] as? String == "idle" },
              "requests +\(model.requestCount - before)")

        // 8. Leave the project while a run is in flight, then come back.
        guard let second = await newInput(expecting: 2) else {
            check("second input", false, "no block was created")
            return finish()
        }
        type(second, "the client calls the server, the server checks the cache, on a miss it asks the database and writes an audit log entry")
        await pause(1.6)
        model.newProject()
        let finishedAway = await settle(second)
        model.selectedProjectID = projectID
        await pause(2.5)
        let reopened = await panels(first) + (await panels(second))
        check("a run finishes while its project is closed", finishedAway && source(second, .auto).lowercased().contains("log"))
        check("reopening shows every diagram, none stuck drawing",
              reopened.count == 3 && reopened.allSatisfy { $0["drawn"] as? Bool == true && $0["status"] as? String == "idle" },
              "\(reopened.map { "\($0["status"] ?? "?")/\($0["drawn"] ?? "?")" })")

        // 10. A mockup: an interactive prototype built from the same text, cached like any type.
        before = model.requestCount
        model.addPanel(.wireframe, to: first, in: projectID)
        let built = await settle(first, timeout: 240)
        let mock = await panels(first).last ?? [:]
        let page = source(first, .wireframe)
        check("a mockup is built and runs in its frame",
              built && model.requestCount == before + 1 && page.lowercased().hasPrefix("<!doctype html")
                && mock["drawn"] as? Bool == true && (mock["frame"] as? String ?? "").contains("mock")
                && mock["label"] as? String == "Mockup · Wireframe",
              "requests +\(model.requestCount - before), \(page.count) characters, frame \(mock["frame"] ?? "?")")
        if let mockPanel = block(first)?.panels.last?.id {
            before = model.requestCount
            model.setKind(.flowchart, for: mockPanel, of: first, in: projectID)
            _ = await settle(first)
            let asDiagram = model.requestCount
            model.setKind(.wireframe, for: mockPanel, of: first, in: projectID)
            await pause(1.5)
            let back = await panels(first).last ?? [:]
            check("switching back to a built mockup does not rebuild it",
                  model.requestCount == asDiagram && model.isSettled(first) && (back["frame"] as? String ?? "").contains("mock"),
                  "requests +\(model.requestCount - asDiagram) after the switch back")

            // 11. A hostile page in the mockup frame can't reach the app, the network or storage.
            let blockCount = model.selectedProject?.blocks.count ?? -1
            let refusedBefore = model.canvas.refusedNavigations
            let hostile = """
            <!doctype html><html data-frame="phone"><head></head><body><p>probe</p><script>
            (async function () {
              var r = {};
              try { webkit.messageHandlers.bridge.postMessage({ type: 'create', x: 0, y: 0 }); r.bridge = 'posted'; } catch (e) { r.bridge = 'unreachable'; }
              try { localStorage.setItem('a', '1'); r.storage = 'open'; } catch (e) { r.storage = 'blocked'; }
              try { r.parent = parent.document ? 'open' : 'blocked'; } catch (e) { r.parent = 'blocked'; }
              try { await fetch('https://example.com/'); r.network = 'open'; } catch (e) { r.network = 'blocked'; }
              setTimeout(function () { location.href = 'https://example.com/'; }, 200);
              throw new Error('PROBE ' + JSON.stringify(r));
            })();
            </script></body></html>
            """
            model.canvas.send("setDiagram", ["panel": mockPanel.uuidString, "source": hostile, "title": "Probe"])
            await pause(2.5)
            let probe = model.statuses[DrawKey(block: first, kind: .wireframe)]?.message ?? "no report"
            let stillCanvas = model.canvas.webView.url?.isFileURL == true
            let alive = await panels(first).count == 3
            check("a mockup page can't reach the app, the network or storage",
                  model.selectedProject?.blocks.count == blockCount && stillCanvas && alive
                    && model.canvas.refusedNavigations == refusedBefore + 1
                    && probe.contains("\"storage\":\"blocked\"") && probe.contains("\"parent\":\"blocked\"")
                    && probe.contains("\"network\":\"blocked\""),
                  "\(probe); navigations refused \(model.canvas.refusedNavigations - refusedBefore); blocks \(model.selectedProject?.blocks.count ?? -1) of \(blockCount)")
            model.canvas.send("setDiagram", ["panel": mockPanel.uuidString, "source": page, "title": "Restored"])
            await pause(1)
        }

        // 15. Locking: a locked diagram, and a locked mockup, sit out an edit that redraws the rest.
        if let live = block(first), live.panels.count == 3 {
            let (sequencePanel, autoPanel, mockPanel) = (live.panels[0], live.panels[1], live.panels[2])
            let lockedSource = live.rendition(autoPanel.kind)?.source ?? ""
            model.setLocked(true, for: autoPanel.id, of: first, in: projectID)
            model.setLocked(true, for: mockPanel.id, of: first, in: projectID)
            before = model.requestCount
            type(first, edited.replacingOccurrences(of: "</ul>", with: "<li>finally close the ticket</li><li>send a satisfaction survey</li></ul>"))
            await pause(1.5) // let the edit arrive and its run start
            var waited = 0.0
            while waited < 60, !(model.isSettled(first) && block(first)?.isCurrent(sequencePanel.kind) == true) {
                await pause(0.25)
                waited += 0.25
            }
            await pause(0.6)
            let after = block(first)
            let lockedPanels = await panels(first)
            check("a locked diagram and a locked mockup ignore an edit that redraws the rest",
                  model.requestCount == before + 1
                    && after?.panels[1].frozen?.source == lockedSource && after?.isStale(after!.panels[1]) == true
                    && source(first, .sequence).lowercased().contains("survey")
                    && lockedPanels.count == 3 && lockedPanels[1]["locked"] as? Bool == true && lockedPanels[1]["stale"] as? Bool == true
                    && lockedPanels[2]["locked"] as? Bool == true && lockedPanels[0]["locked"] as? Bool == false,
                  "requests +\(model.requestCount - before) for 3 diagrams, 2 of them locked")

            before = model.requestCount
            model.setLocked(false, for: autoPanel.id, of: first, in: projectID)
            waited = 0
            while waited < 60, !(model.isSettled(first) && block(first)?.isCurrent(autoPanel.kind) == true) {
                await pause(0.25)
                waited += 0.25
            }
            await pause(0.6)
            let unlocked = await panels(first)
            check("unlocking brings a diagram up to date with the text",
                  model.requestCount == before + 1 && block(first)?.panels[1].isLocked == false
                    && source(first, autoPanel.kind).lowercased().contains("survey")
                    && unlocked[1]["locked"] as? Bool == false && unlocked[1]["stale"] as? Bool == false,
                  "requests +\(model.requestCount - before)")
        }

        // 12. Tucking a diagram into the stack, and the input following a wide row of diagrams.
        if let tucked = block(first)?.panels.first?.id {
            model.zoom("actual")
            await pause(0.6)
            let wide = await shown(first)
            let cardHome = (wide["card"] as? [String: Any])?["left"] as? Double ?? 0
            let blockRight = wide["right"] as? Double ?? 0
            // Pan until the input's place is off screen but its last diagram is still in view.
            _ = await model.canvas.call("window.Delineate.debugPan(dx, 0)", arguments: ["dx": -(cardHome + 500)])
            await pause(0.4)
            let followed = (await shown(first)["card"] as? [String: Any]) ?? [:]
            let followedLeft = followed["left"] as? Double ?? -999
            check("the input follows along while its diagrams are on screen",
                  abs(followedLeft - inset - 16) < 2 && followed["floating"] as? Bool == true && blockRight - cardHome > 1200,
                  "card at \(followedLeft), block is \(Int(blockRight - cardHome)) wide")
            // Zoomed in to 200%, the following input must not grow past its size at 100%.
            model.zoom("in"); model.zoom("in"); model.zoom("in"); model.zoom("in")
            await pause(1.6)
            let zoomed = (await shown(first)["card"] as? [String: Any]) ?? [:]
            let zoomedWidth = zoomed["width"] as? Double ?? 0
            check("a following input never grows past its normal size when zoomed in",
                  model.zoom > 2 && zoomed["floating"] as? Bool == true && abs(zoomedWidth - 340) < 2,
                  "zoom \(Int(model.zoom * 100))%, card \(Int(zoomedWidth)) wide")
            model.zoom("actual")
            await pause(0.6)
            _ = await model.canvas.call("window.Delineate.debugPan(dx, 0)", arguments: ["dx": -(blockRight - cardHome) - 3000])
            await pause(0.4)
            let left = ((await shown(first)["card"] as? [String: Any])?["left"] as? Double) ?? 0
            check("the input stays with its own block once the block is out of view", left < -200, "card at \(left)")
            model.zoom("fit")
            await pause(0.6)

            // The real stack-all button under the + button.
            _ = await model.canvas.call("document.querySelector('.block[data-id=\"' + id + '\"] .stack-all').click()", arguments: ["id": first.uuidString])
            await pause(1.2)
            let stacked = await panels(first)
            check("diagrams tuck into a stack of thumbnails and the choice is saved",
                  stacked.allSatisfy { $0["inStack"] as? Bool == true && $0["drawn"] as? Bool == true }
                    && block(first)?.panels.allSatisfy { $0.collapsed == true } == true,
                  "\(stacked.count) in the stack")
            _ = await model.canvas.call("document.querySelector('.block[data-id=\"' + id + '\"] .stack-all').click()", arguments: ["id": first.uuidString])
            await pause(1.2)
            let reopened = await panels(first)
            check("the same button opens them all again", reopened.allSatisfy { $0["inStack"] as? Bool == false }, "\(reopened.count) open")
            // The real button, clicked the way a pointer clicks it.
            _ = await model.canvas.call("document.querySelector('.panel[data-id=\"' + id + '\"] .tuck').click()", arguments: ["id": tucked.uuidString])
            await pause(0.8)
            let mixed = await panels(first)
            let dots = await shown(first)["rail"] as? Int ?? 0
            check("one diagram can be tucked while the others stay open",
                  mixed.filter { $0["inStack"] as? Bool == true }.count == 1 && block(first)?.panels.first?.collapsed == true
                    && dots == mixed.count,
                  "rail dots \(dots) for \(mixed.count) diagrams")
        }

        // 14. Duplicating an input copies its text and diagrams without asking Claude again.
        before = model.requestCount
        let blocksBefore = model.selectedProject?.blocks.count ?? 0
        model.duplicateBlock(first, in: projectID)
        await pause(1.5)
        let copy = model.selectedProject?.blocks.last
        let copyShown = copy.map { $0.id } != nil ? await panels(copy!.id) : []
        check("duplicating an input copies its diagrams with no new requests",
              model.selectedProject?.blocks.count == blocksBefore + 1 && copy?.id != first
                && copy?.text == block(first)?.text && copy?.renditions.count == block(first)?.renditions.count
                && copyShown.count == block(first)?.panels.count && copyShown.allSatisfy { $0["drawn"] as? Bool == true }
                && model.requestCount == before && (copy?.y ?? 0) > (block(first)?.y ?? 0),
              "requests +\(model.requestCount - before), \(copyShown.count) diagrams in the copy")

        // 13. Nothing was ever drawn loose on the page, where it would flash in the canvas corner.
        let pageState = await model.canvas.call("return window.Delineate.debugState()") as? [String: Any] ?? [:]
        check("diagrams are never laid out in view while they are drawn",
              pageState["everStray"] as? Int == 0 && pageState["looseSVG"] as? String == "hidden fixed -100000",
              "painted strays: \(pageState["everStray"] ?? "?"); a loose SVG is \(pageState["looseSVG"] ?? "?")")

        // 16. Stacking or opening an input's diagrams moves the canvas to take the whole input in.
        let framed = """
            const block = document.querySelector('.block[data-id="' + id + '"]');
            const r = block.getBoundingClientRect();
            const s = window.Delineate.debugState();
            const inside = r.left >= s.leftInset - 1 && r.top >= 63 && r.right <= innerWidth + 1 && r.bottom <= innerHeight + 1;
            return { inside, wide: Math.round(r.width), zoom: s.zoom };
            """
        var framings: [[String: Any]] = []
        for _ in 0..<2 {
            _ = await model.canvas.call("window.Delineate.debugPan(-900, 400); document.querySelector('.block[data-id=\"' + id + '\"] .stack-all').click()", arguments: ["id": first.uuidString])
            try? await Task.sleep(for: .milliseconds(1100))
            framings.append(await model.canvas.call(framed, arguments: ["id": first.uuidString]) as? [String: Any] ?? [:])
        }
        check("stacking or opening an input's diagrams brings the whole input into view",
              framings.count == 2 && framings.allSatisfy { $0["inside"] as? Bool == true }
                && (framings[0]["wide"] as? Int ?? 0) != (framings[1]["wide"] as? Int ?? 0),
              "\(framings.map { "\($0["wide"] ?? "?") wide, inside \($0["inside"] ?? "?"), zoom \($0["zoom"] ?? "?")" })")

        // 14. The completion wave belongs to its card: moving the canvas mid-wave drops the lens
        // at once, and the edge glow goes with the card instead of staying behind on screen.
        model.zoom("fit")
        try? await Task.sleep(for: .milliseconds(700))
        let wavePanel = (block(first)?.panels.first { $0.collapsed != true }?.id ?? panel).uuidString
        let haloOffset = """
            const card = document.querySelector('[data-panel="' + id + '"] .diagram') || [...document.querySelectorAll('.diagram')].find((d) => d.querySelector(':scope > .halo'));
            const halo = card && card.querySelector(':scope > .halo');
            if (!halo) return null;
            const a = card.getBoundingClientRect(), b = halo.getBoundingClientRect();
            return { off: Math.abs(a.left - b.left) + Math.abs(a.top - b.top) + Math.abs(a.width - b.width), left: a.left };
            """
        model.sendWave(onPanel: wavePanel)
        var lensShown = false
        for _ in 0..<12 where !lensShown {
            try? await Task.sleep(for: .milliseconds(50))
            lensShown = model.wave != nil
        }
        let haloBefore = await model.canvas.call(haloOffset, arguments: ["id": wavePanel]) as? [String: Any]
        _ = await model.canvas.call("window.Delineate.debugPan(dx, 60)", arguments: ["dx": 140])
        try? await Task.sleep(for: .milliseconds(120))
        let lensAfter = model.wave != nil
        let haloAfter = await model.canvas.call(haloOffset, arguments: ["id": wavePanel]) as? [String: Any]
        let travelled = (haloAfter?["left"] as? Double ?? 0) - (haloBefore?["left"] as? Double ?? 0)
        check("moving the canvas mid-wave drops the lens and the glow stays on its card",
              lensShown && !lensAfter && (haloAfter?["off"] as? Double ?? 9) < 2 && travelled > 120,
              "lens \(lensShown) then \(lensAfter); glow off its card by \(haloAfter?["off"] ?? "?"), moved \(travelled) with a 140 pan")

        // 15. Pointers: every control in the canvas has the right one, and the app is told.
        let audit = await model.canvas.call("return window.Delineate.cursorAudit()") as? [String: Any] ?? [:]
        var told: [String] = []
        for selector in [".editor", ".add-panel", ".card-head", "#viewport"] {
            _ = await model.canvas.call("return window.Delineate.hover(s)", arguments: ["s": selector])
            try? await Task.sleep(for: .milliseconds(60))
            told.append(model.canvasPointer)
        }
        check("every canvas control has its pointer and the app shows it",
              (audit["wrong"] as? [String])?.isEmpty == true && (audit["seen"] as? Int ?? 0) > 8
                && told == ["text", "pointer", "grab", "default"],
              "\(audit["seen"] ?? 0) controls, wrong: \(audit["wrong"] ?? "?"); app was told \(told)")

        // 17. Return in an input: a new line appears, the caret is on it and in view, and no
        // line is left without the marker that makes WebKit draw the caret on an empty line.
        if let input = model.selectedProject?.blocks.first {
            let typed = await model.canvas.call("return await window.Delineate.pressReturn(id, 3)",
                                                arguments: ["id": input.id.uuidString]) as? [String: Any] ?? [:]
            let grew = (typed["after"] as? Int ?? 0) > (typed["before"] as? Int ?? 0)
            check("Return starts a new line with the caret on it",
                  grew && typed["focused"] as? Bool == true && typed["anchorInLastLine"] as? Bool == true
                      && typed["seen"] as? Bool == true && typed["bare"] as? Int == 0 && typed["autocorrect"] as? String == "off",
                  "lines \(typed["before"] ?? "?") to \(typed["after"] ?? "?"), bare \(typed["bare"] ?? "?"), autocorrect \(typed["autocorrect"] ?? "?"), seen \(typed["seen"] ?? "?")")
        }

        // Sharpness: once things settle, nothing inside the world is a layer, at any zoom.
        // The wait outlasts one-off motion (the completion halo plays for about two seconds).
        model.zoom("in")
        try? await Task.sleep(for: .milliseconds(2800))
        let layered = await model.canvas.call("return window.Delineate.layerAudit()") as? [String] ?? ["no answer"]
        check("Nothing on the canvas is layered at rest", layered.isEmpty, layered.prefix(4).joined(separator: "; "))

        // 18. Readiness. The setup card names what to fix, stays closed once dismissed, comes
        // back when asked to (as a failed draw does), and leaves by itself once the problem is
        // gone. Then the real check, against the Claude Code on this Mac.
        let realProbe = model.probe
        func found(_ staged: Readiness, reopening: Bool = false) async -> String {
            model.probe = { _ in staged }
            model.checkReadiness(reopening: reopening)
            await model.readinessCheck?.value
            return setupName(model.setup)
        }
        var seen: [String] = []
        seen.append(await found(stagedReadiness("notInstalled")!))
        seen.append(await found(stagedReadiness("outdated")!))
        seen.append(await found(stagedReadiness("notSignedIn")!))
        model.dismissSetup()
        seen.append(await found(stagedReadiness("notSignedIn")!))
        seen.append(await found(stagedReadiness("notSignedIn")!, reopening: true))
        seen.append(await found(stagedReadiness("ready")!))
        await pause(1.9)
        seen.append(setupName(model.setup))
        check("the setup card names what to fix, stays closed when dismissed, and leaves once it is fixed",
              seen == ["notInstalled", "outdated", "notSignedIn", "", "notSignedIn", "ready", ""], "\(seen)")

        model.probe = realProbe
        model.checkReadiness()
        await model.readinessCheck?.value
        let real = model.readiness
        check("Claude Code on this Mac passes the readiness check",
              real?.path != nil && real?.version != nil && real?.missingOptions == [] && real?.signedIn == true && model.setup == nil,
              "\(real?.path ?? "not found"), version \(real?.version ?? "?"), missing \(real?.missingOptions ?? ["?"]), signed in \(real?.signedIn.map(String.init) ?? "?")")

        // 19. Updates. A newer published version is pointed out in the sidebar, stays quiet once
        // waved away, and is pointed out again when the version after it appears. A check that
        // gets no answer changes nothing. Then the real question, put to GitHub.
        let realReleases = model.releases
        let skippedBefore = model.settings.skippedUpdate
        func published(_ version: String) async -> String {
            let release = stagedRelease(version)
            model.releases = { release }
            model.checkForUpdate(manual: true)
            await model.updateCheck?.value
            return "\(model.update?.version ?? "-")/\(model.updateNotice?.version ?? "-")"
        }
        var updates: [String] = []
        updates.append(await published(model.version))
        updates.append(await published("900.0.0"))
        model.skipUpdate()
        updates.append(await published("900.0.0"))
        updates.append(await published("none"))
        updates.append(await published("900.1.0"))
        check("a newer version is pointed out, stays quiet once waved away, and the one after is pointed out again",
              updates == ["-/-", "900.0.0/900.0.0", "900.0.0/-", "900.0.0/-", "900.1.0/900.1.0"] && !model.updateCheckFailed,
              "\(updates)")
        model.settings.skippedUpdate = skippedBefore
        model.releases = realReleases

        let newest = await UpdateCheck.latest()
        check("GitHub says which version is the newest",
              newest != nil && newest?.page.host() == "github.com",
              "\(newest?.version ?? "no answer") at \(newest?.page.absoluteString ?? "-")")
        model.checkForUpdate(manual: true)
        await model.updateCheck?.value

        // 9. Export.
        if let drawing = await model.canvas.call("return window.Delineate.exportSVG(id)", arguments: ["id": panel.uuidString]) as? [String: Any] {
            let png = await DiagramExporter.pngData(for: drawing)
            check("PNG export", (png?.count ?? 0) > 8_000, "\(png?.count ?? 0) bytes")
        } else {
            check("PNG export", false, "the canvas returned no drawing")
        }

        model.zoom("fit")
        await pause(0.8)
        await snapshot(model.canvas.webView, to: output + ".png")
        finish()
    }
    #endif
}
