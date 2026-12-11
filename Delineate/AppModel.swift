import AppKit
import Observation
import SwiftUI

enum BlockStatus: Equatable {
    case idle
    case working
    case error(String)

    var name: String {
        switch self {
        case .idle: "idle"
        case .working: "working"
        case .error: "error"
        }
    }

    var message: String? {
        if case .error(let message) = self { return message }
        return nil
    }
}

/// One drawing job: a block's text in one diagram type. Every panel of that type in the block
/// shows its result, so the work and its status are tracked per key, not per panel.
struct DrawKey: Hashable {
    var block: UUID
    var kind: DiagramKind
}

/// What the setup card over the canvas is saying.
enum SetupState: Equatable {
    case problem(Readiness.Problem)
    /// Shown for a moment once the problem is gone, so fixing it is acknowledged.
    case ready
}

/// Ties the pieces together: the project store, the canvas page, and the Claude calls.
@Observable
final class AppModel {
    let store: ProjectStore
    let settings: AppSettings
    @ObservationIgnored let canvas = CanvasBridge()

    var selectedProjectID: UUID? {
        didSet {
            guard selectedProjectID != oldValue else { return }
            settings.lastProjectID = selectedProjectID?.uuidString
            showingSettings = false
            loadCanvas()
        }
    }

    /// The wave crossing the canvas right now, if any.
    private(set) var wave: CompletionWave?

    /// Settings take over the main area of the window while this is on.
    var showingSettings = false
    /// The pointer the canvas page wants under the mouse, as a CSS cursor name.
    private(set) var canvasPointer = "default"

    /// Current canvas zoom, shown in the zoom control.
    private(set) var zoom = 1.0
    /// A problem the person has to fix outside the canvas, such as Claude Code not being signed in.
    var notice: String?
    private(set) var statuses: [DrawKey: BlockStatus] = [:]

    /// Whether this Mac can draw: Claude Code found, recent enough, signed in. Nil until the
    /// first check comes back.
    private(set) var readiness: Readiness?
    /// True while Claude Code is being asked.
    private(set) var checkingReadiness = false
    /// The setup card, while there is something to fix or it has just been fixed.
    private(set) var setup: SetupState?
    /// How the app asks whether Claude Code is ready, given the location typed into Settings.
    /// Replaceable so tests and the scripted run can stage each answer.
    @ObservationIgnored var probe: @Sendable (String) -> Readiness
    /// The check in flight, if any.
    @ObservationIgnored private(set) var readinessCheck: Task<Void, Never>?
    /// The person closed the setup card without fixing the problem. It stays away until a
    /// draw fails, which is worth saying again.
    @ObservationIgnored private var setupDismissed = false
    /// What the banner should say if the next check finds nothing wrong.
    @ObservationIgnored private var noticeIfReady: String?

    /// The newest published version, once GitHub has answered. A check that gets no answer
    /// leaves the last one in place.
    private(set) var latestRelease: AppUpdate?
    /// True while GitHub is being asked.
    private(set) var checkingForUpdate = false
    /// The last check got no answer.
    private(set) var updateCheckFailed = false
    /// The version of this copy, which a published version has to beat.
    @ObservationIgnored let version: String
    /// How the app asks for the newest published version. Replaceable so tests and the scripted
    /// run can stage the answer.
    @ObservationIgnored var releases: @Sendable () async -> AppUpdate?
    /// The check in flight, if any.
    @ObservationIgnored private(set) var updateCheck: Task<Void, Never>?
    /// No unprompted check before this.
    @ObservationIgnored private var nextUpdateCheck = Date.distantPast
    /// How many times Claude has been asked for a diagram since launch.
    @ObservationIgnored private(set) var requestCount = 0

    /// Notes shorter than this aren't worth a diagram yet.
    static let minimumCharacters = 6

    @ObservationIgnored private var debounces: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var generations: [DrawKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var awaitingRender: [DrawKey: PendingDiagram] = [:]
    @ObservationIgnored private var canvasReady = false

    private struct PendingDiagram {
        var projectID: UUID
        var result: DiagramResult
        var digest: String
        var isRepair: Bool
    }

    init(
        store: ProjectStore = ProjectStore(directory: ProjectStore.defaultDirectory),
        settings: AppSettings = AppSettings(),
        probe: @escaping @Sendable (String) -> Readiness = { Readiness.check(override: $0) },
        version: String = UpdateCheck.runningVersion,
        releases: @escaping @Sendable () async -> AppUpdate? = { await UpdateCheck.latest() }
    ) {
        self.store = store
        self.settings = settings
        self.probe = probe
        self.version = version
        self.releases = releases
        canvas.onMessage = { [weak self] message in self?.receive(message) }

        if store.projects.isEmpty {
            store.create(name: "Welcome", blocks: [Welcome.block])
        }
        let last = settings.lastProjectID.flatMap(UUID.init(uuidString:))
        selectedProjectID = store.project(last)?.id ?? store.projects.first?.id
        checkReadiness()
    }

    var selectedProject: Project? { store.project(selectedProjectID) }

    private func block(_ blockID: UUID, in projectID: UUID) -> Block? {
        store.project(projectID)?.blocks.first { $0.id == blockID }
    }

    /// Whether any diagram of this block is being drawn or failed to draw.
    func isSettled(_ blockID: UUID) -> Bool {
        !statuses.keys.contains { $0.block == blockID }
    }

    /// Whether Claude is drawing anything in this project right now, on screen or not.
    func isDrawing(_ project: Project) -> Bool {
        let blocks = Set(project.blocks.map(\.id))
        return statuses.contains { blocks.contains($0.key.block) && $0.value == .working }
    }

    // MARK: Readiness

    /// Asks Claude Code whether it can draw, and shows the setup card if it can't. Runs at
    /// launch, when the app comes back to the front with a problem outstanding, when the
    /// location in Settings changes, and when a draw fails for want of Claude Code.
    /// - Parameters:
    ///   - reopening: show the card even if the person closed it earlier.
    ///   - fallback: what the banner should say if the check finds nothing wrong, for a
    ///     failure the check can't see.
    func checkReadiness(reopening: Bool = false, otherwise fallback: String? = nil) {
        if reopening { setupDismissed = false }
        if let fallback { noticeIfReady = fallback }
        readinessCheck?.cancel()
        checkingReadiness = true
        let probe = probe
        let location = settings.claudePath
        readinessCheck = Task { [weak self] in
            let result = await Task.detached { probe(location) }.value
            guard let self, !Task.isCancelled else { return }
            self.checkingReadiness = false
            self.apply(result)
        }
    }

    private func apply(_ result: Readiness) {
        readiness = result
        let fallback = noticeIfReady
        noticeIfReady = nil

        if let problem = result.problem {
            // The card says it better than the banner would.
            notice = nil
            if !setupDismissed { setup = .problem(problem) }
            return
        }

        setupDismissed = false
        if let fallback { notice = fallback }
        guard case .problem = setup else { return }
        setup = .ready
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            if self?.setup == .ready { self?.setup = nil }
        }
    }

    /// Closes the setup card with the problem still there.
    func dismissSetup() {
        setupDismissed = true
        setup = nil
    }

    /// A draw failed because Claude Code is missing or signed out. The setup card explains it
    /// when the check agrees. When the check sees nothing wrong (a sign-in it can't read,
    /// say), the banner carries the message instead.
    private func claudeUnavailable(_ error: ClaudeError) {
        checkReadiness(reopening: true, otherwise: error.errorDescription)
    }

    // MARK: Updates

    /// A published version newer than this copy.
    var update: AppUpdate? {
        latestRelease.flatMap { UpdateCheck.isNewer($0.version, than: version) ? $0 : nil }
    }

    /// The update to point out in the sidebar. One the person waved away stays in Settings only.
    var updateNotice: AppUpdate? {
        update.flatMap { $0.version == settings.skippedUpdate ? nil : $0 }
    }

    /// Asks GitHub for the newest published version. The window asks unprompted when it opens
    /// and when the app comes back to the front; that happens at most once a day, and not at
    /// all if the person turned it off. The model never asks by itself, so a test that builds
    /// one stays off the network.
    /// - Parameters:
    ///   - manual: the person asked, so check now whatever the setting and the clock say.
    ///   - now: the time of asking, which tests move.
    func checkForUpdate(manual: Bool = false, now: Date = .now) {
        if !manual {
            guard settings.checksForUpdates, now >= nextUpdateCheck else { return }
        }
        // Until an answer says otherwise, don't ask again in a hurry.
        nextUpdateCheck = now.addingTimeInterval(UpdateCheck.retryInterval)
        updateCheck?.cancel()
        checkingForUpdate = true
        let releases = releases
        updateCheck = Task { [weak self] in
            let latest = await releases()
            guard let self, !Task.isCancelled else { return }
            self.checkingForUpdate = false
            self.updateCheckFailed = latest == nil
            guard let latest else { return }
            self.latestRelease = latest
            self.nextUpdateCheck = now.addingTimeInterval(UpdateCheck.interval)
        }
    }

    /// Opens the page the update is downloaded from.
    func openUpdate() {
        if let update { NSWorkspace.shared.open(update.page) }
    }

    /// Stops pointing out this update in the sidebar. The version after it is pointed out again.
    func skipUpdate() {
        if let update { settings.skippedUpdate = update.version }
    }

    // MARK: Projects

    func newProject() {
        let existing = Set(store.projects.map(\.name))
        var name = "Untitled"
        var number = 2
        while existing.contains(name) {
            name = "Untitled \(number)"
            number += 1
        }
        selectedProjectID = store.create(name: name).id
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.update(id) { $0.name = trimmed }
    }

    func deleteProject(_ id: UUID) {
        store.project(id)?.blocks.forEach { cancelWork(for: $0.id) }
        let index = store.projects.firstIndex { $0.id == id }
        store.delete(id)
        if selectedProjectID == id {
            let next = index.map { min($0, store.projects.count - 1) }
            selectedProjectID = next.flatMap { $0 >= 0 ? store.projects[$0].id : nil }
        }
    }

    // MARK: Canvas commands

    func newInput() {
        guard selectedProjectID != nil else { return }
        canvas.send("requestCreate")
    }

    func zoom(_ action: String) {
        canvas.send("zoom", ["action": action])
    }

    /// How much of the canvas's left edge the sidebar covers. The canvas runs underneath the
    /// glass sidebar and frames its contents in what is left.
    var sidebarInset: Double = 0 {
        didSet { if sidebarInset != oldValue { canvas.send("insets", ["left": sidebarInset]) } }
    }

    private func loadCanvas() {
        guard canvasReady else { return }
        canvas.send("insets", ["left": sidebarInset])
        // Reloading the page drops any render it still owed an answer for, so diagrams waiting
        // on that answer are accepted as they are.
        for (key, pending) in awaitingRender { commit(pending, for: key) }
        awaitingRender.removeAll()
        guard let project = selectedProject else {
            canvas.send("load", ["project": ["blocks": [[String: Any]]()]])
            return
        }
        var payload: [String: Any] = ["blocks": project.blocks.map(payload(for:))]
        if let view = project.view {
            payload["view"] = ["x": view.x, "y": view.y, "k": view.k]
            zoom = view.k
        }
        canvas.send("load", ["project": payload])
    }

    private func payload(for block: Block) -> [String: Any] {
        [
            "id": block.id.uuidString,
            "x": block.x,
            "y": block.y,
            "html": block.html,
            "panels": block.panels.map { payload(for: $0, in: block) },
        ]
    }

    private func payload(for panel: Panel, in block: Block) -> [String: Any] {
        let rendition = block.shown(by: panel)
        let status = panel.isLocked ? .idle : statuses[DrawKey(block: block.id, kind: panel.kind)] ?? .idle
        var payload: [String: Any] = [
            "locked": panel.isLocked,
            "stale": block.isStale(panel),
            "id": panel.id.uuidString,
            "kind": panel.kind.rawValue,
            "title": rendition?.title ?? "",
            "source": rendition?.source ?? "",
            "links": (rendition ?? Rendition()).payload["links"] ?? [],
            "status": status.name,
            "collapsed": panel.collapsed ?? false,
        ]
        if let message = status.message { payload["error"] = message }
        return payload
    }

    // MARK: Messages from the canvas

    private func receive(_ message: [String: Any]) {
        guard let type = message["type"] as? String else { return }
        let blockID = (message["id"] as? String).flatMap(UUID.init(uuidString:))
        let panelID = (message["panel"] as? String).flatMap(UUID.init(uuidString:))

        switch type {
        case "ready":
            canvasReady = true
            loadCanvas()
            DebugHooks.canvasDidLoad(self)

        case "cursor":
            canvasPointer = message["cursor"] as? String ?? "default"

        case "waveMoved":
            endWave()

        case "view":
            guard let projectID = selectedProjectID,
                  let x = message["x"] as? Double, let y = message["y"] as? Double, let k = message["k"] as? Double
            else { return }
            zoom = k
            // A view the canvas framed by itself isn't saved; it reframes on the next open.
            guard message["auto"] as? Bool != true else { return }
            store.update(projectID, touch: false) { $0.view = CanvasView(x: x, y: y, k: k) }

        case "create":
            guard let projectID = selectedProjectID,
                  let x = message["x"] as? Double, let y = message["y"] as? Double
            else { return }
            let block = Block(x: x, y: y)
            store.update(projectID) { $0.blocks.append(block) }
            canvas.send("addBlock", ["block": payload(for: block), "focus": true])

        case "moved":
            guard let projectID = selectedProjectID, let blockID,
                  let x = message["x"] as? Double, let y = message["y"] as? Double
            else { return }
            store.updateBlock(blockID, in: projectID) { $0.x = x; $0.y = y }

        case "text":
            guard let projectID = selectedProjectID, let blockID,
                  let html = message["html"] as? String, let text = message["text"] as? String
            else { return }
            textChanged(blockID, in: projectID, html: html, text: text)

        case "rendered":
            // A locked diagram redrawing itself says nothing about the run in flight.
            guard let projectID = selectedProjectID, let blockID, let panelID,
                  let panel = block(blockID, in: projectID)?.panels.first(where: { $0.id == panelID }), !panel.isLocked
            else { return }
            let kind = panel.kind
            diagramRendered(DrawKey(block: blockID, kind: kind), ok: message["ok"] as? Bool ?? false,
                            error: message["error"] as? String, panel: message["panel"] as? String)

        case "retry":
            guard let projectID = selectedProjectID, let blockID, let panelID,
                  let kind = block(blockID, in: projectID)?.panels.first(where: { $0.id == panelID })?.kind
            else { return }
            generate(DrawKey(block: blockID, kind: kind), in: projectID, force: true)

        case "kindMenu":
            guard let projectID = selectedProjectID, let blockID, let panelID, let point = point(in: message),
                  let current = block(blockID, in: projectID)?.panels.first(where: { $0.id == panelID })?.kind
            else { return }
            showKindMenu(at: point, checked: current) { [weak self] kind in
                self?.setKind(kind, for: panelID, of: blockID, in: projectID)
            }

        case "addPanel":
            guard let projectID = selectedProjectID, let blockID, let point = point(in: message) else { return }
            showKindMenu(at: point, checked: nil) { [weak self] kind in
                self?.addPanel(kind, to: blockID, in: projectID)
            }

        case "collapsed":
            guard let projectID = selectedProjectID, let blockID, let panelID,
                  let collapsed = message["collapsed"] as? Bool
            else { return }
            store.updateBlock(blockID, in: projectID) { block in
                guard let index = block.panels.firstIndex(where: { $0.id == panelID }) else { return }
                block.panels[index].collapsed = collapsed ? true : nil
            }

        case "lock":
            guard let projectID = selectedProjectID, let blockID, let panelID,
                  let locked = message["locked"] as? Bool
            else { return }
            setLocked(locked, for: panelID, of: blockID, in: projectID)

        case "panelMenu":
            guard let blockID, let panelID, let point = point(in: message) else { return }
            showPanelMenu(for: panelID, of: blockID, at: point)

        case "blockMenu":
            guard let blockID, let point = point(in: message) else { return }
            showBlockMenu(for: blockID, at: point)

        default:
            break
        }
    }

    private func point(in message: [String: Any]) -> NSPoint? {
        guard let x = message["x"] as? Double, let y = message["y"] as? Double else { return nil }
        return NSPoint(x: x, y: y)
    }

    // MARK: Drawing

    private func textChanged(_ blockID: UUID, in projectID: UUID, html: String, text: String) {
        store.updateBlock(blockID, in: projectID) { $0.html = html; $0.text = text }
        debounces[blockID]?.cancel()
        markStale(blockID, in: projectID)

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Clearing the text clears every diagram drawn from it.
            cancelWork(for: blockID)
            store.updateBlock(blockID, in: projectID) { $0.renditions = [:] }
            for panel in block(blockID, in: projectID)?.livePanels ?? [] {
                sendIfVisible(projectID, "setDiagram", ["panel": panel.id.uuidString, "source": "", "title": ""])
                sendIfVisible(projectID, "setStatus", ["panel": panel.id.uuidString, "status": "idle"])
            }
            return
        }

        debounces[blockID] = Task { [weak self] in
            try? await Task.sleep(for: self?.settings.typingPause ?? .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            // One run per distinct type shown beside this input.
            // One run per distinct type shown beside this input. Locked diagrams sit it out.
            let kinds = Set(self.block(blockID, in: projectID)?.livePanels.map(\.kind) ?? [])
            for kind in kinds { self.generate(DrawKey(block: blockID, kind: kind), in: projectID) }
        }
    }

    func generate(_ key: DrawKey, in projectID: UUID, force: Bool = false, repairing failed: (source: String, error: String)? = nil) {
        guard let block = block(key.block, in: projectID) else { return }
        let notes = block.notes
        let digest = Block.digest(text: notes)
        let rendition = block.rendition(key.kind)
        let alreadyDrawn = !force && failed == nil && block.isCurrent(key.kind)

        if notes.count < Self.minimumCharacters || alreadyDrawn {
            // Nothing to draw for this text. A run started for an earlier version of it (say a
            // word that was typed and then deleted) must not land afterwards.
            if generations[key] != nil || awaitingRender[key] != nil {
                generations.removeValue(forKey: key)?.cancel()
                awaitingRender[key] = nil
                setStatus(.idle, for: key, in: projectID)
                send(to: key, in: projectID, "setDiagram", rendition?.payload ?? Rendition.emptyPayload)
            }
            return
        }

        guard let executable = ClaudeRunner.locate(override: settings.claudePath) else {
            setStatus(.error("Claude Code wasn't found."), for: key, in: projectID)
            claudeUnavailable(.notInstalled)
            return
        }

        generations[key]?.cancel()
        awaitingRender[key] = nil
        setStatus(.working, for: key, in: projectID)
        requestCount += 1

        let previous = rendition?.source ?? ""
        let request = DiagramRequest(
            notes: notes,
            kind: key.kind,
            previousSource: failed?.source ?? (previous.isEmpty ? nil : previous),
            repairError: failed?.error,
            model: settings.model,
            effort: settings.effort,
            executable: executable
        )
        let shownLines = previous.split(separator: "\n").count

        generations[key] = Task { [weak self] in
            do {
                for try await event in ClaudeRunner.stream(request) {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .partial(let source):
                        // Half an HTML document isn't worth showing; a prototype appears whole.
                        guard !key.kind.isMockup else { continue }
                        // A first drawing streams in line by line. A redraw only swaps in once the
                        // new source has caught up, so an existing diagram never shrinks and regrows.
                        let lines = source.split(separator: "\n").count
                        guard lines >= 2, Double(lines) >= Double(shownLines) * 0.85 else { continue }
                        self.send(to: key, in: projectID, "setDiagram", ["source": source, "preview": true])

                    case .finished(let result):
                        self.notice = nil
                        // A drawing that arrives proves Claude Code works, whatever the check thought.
                        if case .problem = self.setup { self.dismissSetup() }
                        let pending = PendingDiagram(projectID: projectID, result: result, digest: digest, isRepair: failed != nil)
                        if self.selectedProjectID == projectID {
                            // The canvas reports back whether the source actually renders.
                            self.awaitingRender[key] = pending
                            self.send(to: key, in: projectID, "setDiagram", Rendition(title: result.title, source: result.source, links: result.links).payload)
                        } else {
                            self.commit(pending, for: key)
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if let claudeError = error as? ClaudeError, claudeError == .notSignedIn || claudeError == .notInstalled {
                    self.claudeUnavailable(claudeError)
                }
                self.generations[key] = nil
                self.setStatus(.error(message), for: key, in: projectID)
            }
        }
    }

    private func diagramRendered(_ key: DrawKey, ok: Bool, error: String?, panel: String? = nil) {
        guard let pending = awaitingRender.removeValue(forKey: key) else {
            // A stored diagram failed to draw while opening a project.
            if !ok, let projectID = selectedProjectID, generations[key] == nil {
                setStatus(.error(error ?? "This diagram couldn't be drawn."), for: key, in: projectID)
            }
            return
        }
        if ok {
            // Worth marking: something appeared that wasn't there before, or a long build ended.
            // An ordinary redraw while typing passes quietly.
            let firstDrawing = block(key.block, in: pending.projectID)?.rendition(key.kind)?.source.isEmpty ?? true
            commit(pending, for: key)
            if let panel, firstDrawing || key.kind.isMockup { sendWave(onPanel: panel) }
            return
        }
        if !pending.isRepair {
            // One automatic repair: hand the parser's complaint back to the model.
            generate(key, in: pending.projectID, force: true,
                     repairing: (source: pending.result.source, error: error ?? "Unknown syntax error"))
            return
        }
        // Still broken. Put the last good diagram back and let the person retry.
        generations[key] = nil
        let lastGood = block(key.block, in: pending.projectID)?.rendition(key.kind)
        send(to: key, in: pending.projectID, "setDiagram", lastGood?.payload ?? Rendition.emptyPayload)
        setStatus(.error(error ?? "Claude wrote a diagram that couldn't be drawn."), for: key, in: pending.projectID)
    }

    /// Plays the completion wave on one diagram's card. The edge glow is the card's own, drawn
    /// by the canvas page. The lens that sweeps the card runs here on a snapshot of the canvas
    /// laid exactly over it, because a shader can't reach inside a web view; so the canvas
    /// says where the card is at this moment, and the lens is dropped the instant the canvas
    /// moves (`endWave`) rather than being left behind on screen.
    func sendWave(onPanel panelID: String) {
        guard settings.completionWave, !Motion.reduced, wave == nil, !showingSettings else { return }
        Task {
            let frame = await canvas.call("return window.Delineate.beginWave(id)", arguments: ["id": panelID])
            guard let card = CompletionWave.Card(frame),
                  let image = try? await canvas.webView.takeSnapshot(configuration: nil),
                  await canvas.call("return window.Delineate.waveHolds()") as? Bool == true
            else { return }
            let wave = CompletionWave(image: image, card: card, started: .now)
            self.wave = wave
            try? await Task.sleep(for: .seconds(CompletionWave.duration))
            if self.wave?.id == wave.id { self.wave = nil }
        }
    }

    /// The canvas moved under the lens, so its snapshot no longer matches what is beneath it.
    private func endWave() { wave = nil }

    private func commit(_ pending: PendingDiagram, for key: DrawKey) {
        store.updateBlock(key.block, in: pending.projectID) { block in
            block.renditions[key.kind.rawValue] = Rendition(
                title: pending.result.title, source: pending.result.source, digest: pending.digest,
                links: pending.result.links
            )
        }
        generations[key] = nil
        setStatus(.idle, for: key, in: pending.projectID)
    }

    private func cancelWork(for blockID: UUID) {
        debounces.removeValue(forKey: blockID)?.cancel()
        for key in generations.keys where key.block == blockID { generations.removeValue(forKey: key)?.cancel() }
        for key in awaitingRender.keys where key.block == blockID { awaitingRender[key] = nil }
        for key in statuses.keys where key.block == blockID { statuses[key] = nil }
    }

    /// Stops drawing a type no panel of the block shows any more.
    private func cancelIfUnused(_ key: DrawKey, in projectID: UUID) {
        guard block(key.block, in: projectID)?.livePanels.contains(where: { $0.kind == key.kind }) != true else { return }
        generations.removeValue(forKey: key)?.cancel()
        awaitingRender[key] = nil
        statuses[key] = nil
    }

    private func setStatus(_ status: BlockStatus, for key: DrawKey, in projectID: UUID) {
        statuses[key] = status == .idle ? nil : status
        var payload: [String: Any] = ["status": status.name]
        if let message = status.message { payload["error"] = message }
        send(to: key, in: projectID, "setStatus", payload)
    }

    /// Sends a message to every panel showing this key, if its project is on screen.
    private func send(to key: DrawKey, in projectID: UUID, _ type: String, _ payload: [String: Any]) {
        guard selectedProjectID == projectID else { return }
        for panel in block(key.block, in: projectID)?.livePanels ?? [] where panel.kind == key.kind {
            var message = payload
            message["panel"] = panel.id.uuidString
            canvas.send(type, message)
        }
    }

    private func sendIfVisible(_ projectID: UUID, _ type: String, _ payload: [String: Any]) {
        if selectedProjectID == projectID { canvas.send(type, payload) }
    }

    // MARK: Panels

    /// Changes the type a panel shows. A type already drawn from the current text appears at
    /// once; only a type that is missing or out of date is sent to Claude.
    func setKind(_ kind: DiagramKind, for panelID: UUID, of blockID: UUID, in projectID: UUID) {
        guard let old = block(blockID, in: projectID)?.panels.first(where: { $0.id == panelID })?.kind, old != kind else { return }
        store.updateBlock(blockID, in: projectID) { block in
            guard let index = block.panels.firstIndex(where: { $0.id == panelID }) else { return }
            block.panels[index].kind = kind
            block.panels[index].frozen = nil // choosing another type is asking for a new drawing
        }
        sendIfVisible(projectID, "setLocked", ["panel": panelID.uuidString, "locked": false, "stale": false])
        cancelIfUnused(DrawKey(block: blockID, kind: old), in: projectID)

        let key = DrawKey(block: blockID, kind: kind)
        let rendition = block(blockID, in: projectID)?.rendition(kind)
        let status = statuses[key] ?? .idle
        sendIfVisible(projectID, "setKind", [
            "panel": panelID.uuidString, "kind": kind.rawValue,
            "source": rendition?.source ?? "", "title": rendition?.title ?? "",
            "links": (rendition ?? Rendition()).payload["links"] ?? [],
        ])
        var statusPayload: [String: Any] = ["panel": panelID.uuidString, "status": status.name]
        if let message = status.message { statusPayload["error"] = message }
        sendIfVisible(projectID, "setStatus", statusPayload)
        if generations[key] == nil { generate(key, in: projectID) }
    }

    // MARK: Locking

    /// Locks a diagram as it stands, or lets it follow the text again. A locked diagram keeps
    /// its own copy, so other diagrams of the same type carry on redrawing without touching it.
    func setLocked(_ locked: Bool, for panelID: UUID, of blockID: UUID, in projectID: UUID) {
        guard let block = block(blockID, in: projectID),
              let panel = block.panels.first(where: { $0.id == panelID }), panel.isLocked != locked
        else { return }
        let key = DrawKey(block: blockID, kind: panel.kind)

        if locked {
            // Only something already drawn can be locked.
            guard let current = block.rendition(panel.kind), !current.source.isEmpty else { return }
            store.updateBlock(blockID, in: projectID) { block in
                guard let index = block.panels.firstIndex(where: { $0.id == panelID }) else { return }
                block.panels[index].frozen = current
            }
            cancelIfUnused(key, in: projectID)
            sendIfVisible(projectID, "setDiagram", current.payload.merging(["panel": panelID.uuidString]) { $1 })
            sendIfVisible(projectID, "setStatus", ["panel": panelID.uuidString, "status": "idle"])
            sendIfVisible(projectID, "setLocked", ["panel": panelID.uuidString, "locked": true, "stale": self.block(blockID, in: projectID).map { $0.isStale($0.panels.first { $0.id == panelID }!) } ?? false])
            return
        }

        store.updateBlock(blockID, in: projectID) { block in
            guard let index = block.panels.firstIndex(where: { $0.id == panelID }) else { return }
            block.panels[index].frozen = nil
        }
        // Back to the live drawing for its type, redrawn if the text moved on while it was locked.
        let live = self.block(blockID, in: projectID)?.rendition(panel.kind)
        let status = statuses[key] ?? .idle
        sendIfVisible(projectID, "setLocked", ["panel": panelID.uuidString, "locked": false, "stale": false])
        sendIfVisible(projectID, "setDiagram", (live?.payload ?? Rendition.emptyPayload).merging(["panel": panelID.uuidString]) { $1 })
        var statusPayload: [String: Any] = ["panel": panelID.uuidString, "status": status.name]
        if let message = status.message { statusPayload["error"] = message }
        sendIfVisible(projectID, "setStatus", statusPayload)
        if generations[key] == nil { generate(key, in: projectID) }
    }

    /// Tells each locked diagram of a block whether the text has changed since it was locked.
    private func markStale(_ blockID: UUID, in projectID: UUID) {
        guard let block = block(blockID, in: projectID) else { return }
        for panel in block.panels where panel.isLocked {
            sendIfVisible(projectID, "setLocked", ["panel": panel.id.uuidString, "locked": true, "stale": block.isStale(panel)])
        }
    }

    func addPanel(_ kind: DiagramKind, to blockID: UUID, in projectID: UUID) {
        let panel = Panel(kind: kind)
        store.updateBlock(blockID, in: projectID) { $0.panels.append(panel) }
        guard let block = block(blockID, in: projectID) else { return }
        sendIfVisible(projectID, "addPanel", ["id": blockID.uuidString, "panel": payload(for: panel, in: block)])
        let key = DrawKey(block: blockID, kind: kind)
        if generations[key] == nil { generate(key, in: projectID) }
    }

    private func removePanel(_ panelID: UUID, of blockID: UUID, in projectID: UUID) {
        guard let block = block(blockID, in: projectID), block.panels.count > 1,
              let kind = block.panels.first(where: { $0.id == panelID })?.kind
        else { return }
        store.updateBlock(blockID, in: projectID) { $0.panels.removeAll { $0.id == panelID } }
        cancelIfUnused(DrawKey(block: blockID, kind: kind), in: projectID)
        sendIfVisible(projectID, "removePanel", ["panel": panelID.uuidString])
    }

    // MARK: Menus

    private func showKindMenu(at point: NSPoint, checked: DiagramKind?, choose: @escaping (DiagramKind) -> Void) {
        let menu = NSMenu()
        for kind in DiagramKind.diagrams {
            menu.addItem(ActionMenuItem(kind.name, symbol: kind.symbol, checked: kind == checked) { choose(kind) })
            if kind == .auto { menu.addItem(.separator()) }
        }
        menu.addItem(.separator())
        let mockup = NSMenuItem(title: "Mockup", action: nil, keyEquivalent: "")
        mockup.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
        mockup.state = checked?.isMockup == true ? .on : .off
        let levels = NSMenu()
        for kind in DiagramKind.mockups {
            levels.addItem(ActionMenuItem(kind.name, symbol: kind.symbol, checked: kind == checked) { choose(kind) })
        }
        mockup.submenu = levels
        menu.addItem(mockup)
        menu.popUp(positioning: nil, at: point, in: canvas.webView)
    }

    private func showPanelMenu(for panelID: UUID, of blockID: UUID, at point: NSPoint) {
        guard let projectID = selectedProjectID, let block = block(blockID, in: projectID),
              let panel = block.panels.first(where: { $0.id == panelID })
        else { return }
        let kind = panel.kind
        let rendition = block.shown(by: panel)
        let hasDiagram = !(rendition?.source ?? "").isEmpty
        let name = rendition?.title ?? ""
        let menu = NSMenu()
        menu.autoenablesItems = false

        let redraw = ActionMenuItem("Redraw", symbol: "arrow.clockwise") { [weak self] in
            self?.generate(DrawKey(block: blockID, kind: kind), in: projectID, force: true)
        }
        redraw.isEnabled = block.notes.count >= Self.minimumCharacters && !panel.isLocked
        menu.addItem(redraw)
        let lock = ActionMenuItem(panel.isLocked ? "Unlock" : "Lock", symbol: panel.isLocked ? "lock.open" : "lock") { [weak self] in
            self?.setLocked(!panel.isLocked, for: panelID, of: blockID, in: projectID)
        }
        lock.isEnabled = panel.isLocked || hasDiagram
        menu.addItem(lock)
        menu.addItem(.separator())

        let source = rendition?.source ?? ""
        let fileName = name.isEmpty ? (kind.isMockup ? "Prototype" : "Diagram") : name
        let exports: [NSMenuItem]
        if kind.isMockup {
            exports = [
                ActionMenuItem("Restart Prototype", symbol: "arrow.counterclockwise") { [weak self] in
                    self?.canvas.send("restartMockup", ["panel": panelID.uuidString])
                },
                ActionMenuItem("Open in Browser", symbol: "safari") {
                    DiagramExporter.openInBrowser(source, named: fileName)
                },
                ActionMenuItem("Copy HTML", symbol: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                },
                ActionMenuItem("Export HTML\u{2026}", symbol: "square.and.arrow.up") {
                    Task { await DiagramExporter.exportHTML(source, suggestedName: fileName) }
                },
            ]
        } else {
            exports = [
                ActionMenuItem("Copy as Image", symbol: "photo.on.rectangle") { [weak self] in
                    self?.export(panelID, named: name, as: .clipboardImage)
                },
                ActionMenuItem("Copy Mermaid Source", symbol: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                },
                ActionMenuItem("Export PNG\u{2026}", symbol: "square.and.arrow.up") { [weak self] in
                    self?.export(panelID, named: name, as: .png)
                },
                ActionMenuItem("Export SVG\u{2026}", symbol: "square.and.arrow.up") { [weak self] in
                    self?.export(panelID, named: name, as: .svg)
                },
            ]
        }
        exports.forEach { $0.isEnabled = hasDiagram; menu.addItem($0) }
        menu.addItem(.separator())

        menu.addItem(ActionMenuItem("Duplicate", symbol: "plus.square.on.square") { [weak self] in
            // A second view of the same thing, ready to be switched to another type.
            self?.addPanel(kind, to: blockID, in: projectID)
        })
        let remove = ActionMenuItem(kind.isMockup ? "Remove Mockup" : "Remove Diagram", symbol: "minus.circle") { [weak self] in
            self?.removePanel(panelID, of: blockID, in: projectID)
        }
        remove.isEnabled = block.panels.count > 1
        menu.addItem(remove)
        menu.popUp(positioning: nil, at: point, in: canvas.webView)
    }

    private func showBlockMenu(for blockID: UUID, at point: NSPoint) {
        guard let projectID = selectedProjectID else { return }
        let menu = NSMenu()
        let panels = block(blockID, in: projectID)?.panels ?? []
        if panels.contains(where: { $0.collapsed != true }) {
            menu.addItem(ActionMenuItem("Stack Diagrams", symbol: "square.stack") { [weak self] in
                self?.canvas.send("collapseAll", ["id": blockID.uuidString, "collapsed": true])
            })
        }
        if panels.contains(where: { $0.collapsed == true }) {
            menu.addItem(ActionMenuItem("Open All Diagrams", symbol: "rectangle.split.3x1") { [weak self] in
                self?.canvas.send("collapseAll", ["id": blockID.uuidString, "collapsed": false])
            })
        }
        menu.addItem(ActionMenuItem("Duplicate", symbol: "plus.square.on.square") { [weak self] in
            self?.duplicateBlock(blockID, in: projectID)
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Delete Input", symbol: "trash") { [weak self] in
            self?.deleteBlock(blockID, in: projectID)
        })
        menu.popUp(positioning: nil, at: point, in: canvas.webView)
    }

    /// Copies an input with its text and every diagram already drawn from it, so the copy
    /// costs no Claude calls until its text changes.
    func duplicateBlock(_ blockID: UUID, in projectID: UUID) {
        Task {
            let spot = await canvas.call("return window.Delineate.spotBelow(id)", arguments: ["id": blockID.uuidString]) as? [String: Any]
            guard var copy = block(blockID, in: projectID) else { return }
            copy.id = UUID()
            copy.panels = copy.panels.map { Panel(kind: $0.kind, collapsed: $0.collapsed, frozen: $0.frozen) }
            copy.x = spot?["x"] as? Double ?? copy.x + 40
            copy.y = spot?["y"] as? Double ?? copy.y + 40
            store.update(projectID) { $0.blocks.append(copy) }
            sendIfVisible(projectID, "addBlock", ["block": payload(for: copy), "focus": true])
        }
    }

    private func deleteBlock(_ blockID: UUID, in projectID: UUID) {
        cancelWork(for: blockID)
        store.update(projectID) { $0.blocks.removeAll { $0.id == blockID } }
        canvas.send("removeBlock", ["id": blockID.uuidString])
    }

    private func export(_ panelID: UUID, named name: String, as format: DiagramExporter.Format) {
        Task {
            guard let drawing = await canvas.call("return window.Delineate.exportSVG(id)", arguments: ["id": panelID.uuidString]) as? [String: Any] else { return }
            await DiagramExporter.export(drawing, as: format, suggestedName: name.isEmpty ? "Diagram" : name)
        }
    }
}

/// The sample that greets a first launch, already drawn so nothing has to load.
enum Welcome {
    static let text = """
    How Delineate works
    - Write your thinking in this box
      - steps, branches, loose ideas, anything
      - Tab indents a line, Shift-Tab brings it back
    - Pause for a moment
      - Claude reads the notes
      - and picks the diagram that fits
    - Not what you meant?
      - keep writing, it redraws
      - or pick a type on the diagram itself
    - Want a second view of the same notes? Press + beside the diagram
    """

    static var html: String {
        text.split(separator: "\n").map { row -> String in
            let indent = row.prefix { $0 == " " }.count / 2
            var content = row.trimmingCharacters(in: .whitespaces)
            let bulleted = content.hasPrefix("- ")
            if bulleted { content.removeFirst(2) }
            return "<p class=\"line\" data-level=\"\(indent)\" data-kind=\"\(bulleted ? "bullet" : "plain")\">\(content)</p>"
        }.joined()
    }

    static let source = """
    flowchart TD
        Write(["Write your thinking"]):::accent --> Pause["Pause for a moment"]
        Pause --> Read["Claude reads the notes"]
        Read --> Pick["Picks the diagram that fits"]
        Pick --> Right{"What you meant?"}
        Right -->|"Yes"| More(["Add a second view with +"]):::success
        Right -->|"Not quite"| Fix{"How to fix it?"}
        Fix -->|"Keep writing"| Pause
        Fix -->|"Pick a type"| Pick
    """

    static var block: Block {
        Block(
            x: 0, y: 0, html: html, text: text,
            renditions: [DiagramKind.auto.rawValue: Rendition(
                title: "How Delineate works", source: source, digest: Block.digest(text: text)
            )]
        )
    }
}
