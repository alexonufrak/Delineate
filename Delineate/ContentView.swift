import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            Sidebar()
                // The sidebar's width is ours to set, so its edge can have a generous, visible
                // handle instead of the system's hairline.
                .navigationSplitViewColumnWidth(
                    min: model.settings.sidebarWidth, ideal: model.settings.sidebarWidth, max: model.settings.sidebarWidth
                )
        } detail: {
            ZStack {
                if model.selectedProject != nil {
                    CanvasPane()
                        .transition(.opacity)
                } else {
                    ContentUnavailableView {
                        Label("No Project", systemImage: "rectangle.dashed")
                    } description: {
                        Text("Each project is its own canvas.")
                    } actions: {
                        Button("New Project") { model.newProject() }
                            .pointerStyle(.link)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }

                if model.showingSettings {
                    SettingsPage()
                        .transition(Motion.reduced
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.985)).combined(with: .offset(y: 14)),
                                removal: .opacity.combined(with: .scale(scale: 0.99))
                            ))
                        .zIndex(1)
                }

                // Settings shows the same checks in full, so the card steps aside for it.
                if let setup = model.setup, !model.showingSettings {
                    SetupCard(state: setup)
                        // With Reduce Motion the good news fades in as a card of its own
                        // instead of the card resizing.
                        .id(Motion.reduced && setup == .ready)
                        .transition(Motion.reduced
                            ? .opacity
                            : .asymmetric(
                                insertion: .scale(scale: 0.9).combined(with: .opacity),
                                // Leaving is quicker than arriving.
                                removal: .opacity.combined(with: .scale(scale: 0.97)).animation(.easeIn(duration: 0.17))
                            ))
                        .zIndex(2)
                }
            }
            .animation(Motion.smooth, value: model.selectedProject == nil)
            .animation(Motion.settle, value: model.showingSettings)
            .animation(Motion.reduced ? Motion.smooth : Motion.settle, value: model.setup)
            // No bar behind the toolbar: its title and buttons float as Liquid Glass over the canvas.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .navigationTitle(model.showingSettings ? "Settings" : model.selectedProject?.name ?? "Delineate")
            .toolbar(removing: .title)
            .toolbar { DetailToolbar() }
        }
        .frame(minWidth: 860, minHeight: 540)
        .onAppear { applyAppearance() }
        .onChange(of: model.settings.appearance) { applyAppearance() }
        // Is a newer version out? Asked once the window is up, and again below when the app
        // comes back to the front after a day, for a copy that is left open.
        .task { model.checkForUpdate() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from Terminal, most likely: see whether what was wrong with Claude Code is fixed.
            if model.readiness?.problem != nil { model.checkReadiness() }
            model.checkForUpdate()
        }
    }

    private func applyAppearance() {
        switch model.settings.appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

/// The app's shared motion. One place, so every native animation feels like the same hand made
/// it, and so it matches the springs the canvas uses (see AGENTS.md, "Motion").
enum Motion {
    /// Things changing place or size.
    static let settle = Animation.spring(duration: 0.42, bounce: 0.18)
    /// Small things responding to a click or hover.
    static let snap = Animation.spring(duration: 0.28, bounce: 0.3)
    /// Quiet fades between states.
    static let smooth = Animation.smooth(duration: 0.3)

    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// The top bar: the title and the main action, each on its own piece of system glass.
private struct DetailToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model
    @State private var added = 0

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Text(model.showingSettings ? "Settings" : model.selectedProject?.name ?? "Delineate")
                .font(.headline)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .contentTransition(.opacity)
                .animation(Motion.smooth, value: model.showingSettings)
        }
        ToolbarItem(placement: .primaryAction) {
            if model.showingSettings {
                Button("Done") { model.showingSettings = false }
                    .keyboardShortcut(.cancelAction)
                    .pointerStyle(.link)
            } else if model.selectedProject != nil {
                Button {
                    added += 1
                    model.newInput()
                } label: {
                    Label("New Input", systemImage: "plus")
                        .symbolEffect(.bounce, value: added)
                }
                .help("Add an input to this canvas (\u{21E7}\u{2318}N)")
                .pointerStyle(.link)
            }
        }
    }
}

// MARK: Sidebar

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: UUID?
    @State private var deleting: Project?
    @State private var created = 0

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = model.settings

        List(selection: $model.selectedProjectID) {
            Section("Projects") {
                ForEach(model.store.projects) { project in
                    ProjectRow(project: project, isDrawing: model.isDrawing(project), isRenaming: renaming == project.id) { name in
                        if let name { model.rename(project.id, to: name) }
                        renaming = nil
                    }
                    .tag(project.id)
                    .pointerStyle(renaming == project.id ? .horizontalText : .link)
                    // Clicking the project that is already selected still leaves Settings.
                    .simultaneousGesture(TapGesture().onEnded { model.showingSettings = false })
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") { renaming = project.id }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = project }
                    }
                }
            }
        }
        // Projects slide into and out of the list instead of jumping.
        .animation(Motion.settle, value: model.store.projects.map(\.id))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let update = model.updateNotice {
                    UpdateNotice(update: update)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .transition(Motion.reduced
                            ? .opacity
                            : .asymmetric(
                                insertion: .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity),
                                // Leaving is quicker than arriving.
                                removal: .opacity.combined(with: .scale(scale: 0.97)).animation(.easeIn(duration: 0.17))
                            ))
                }
                bottomBar
            }
            .animation(Motion.reduced ? Motion.smooth : Motion.settle, value: model.updateNotice)
        }
        .overlay(alignment: .trailing) {
            SidebarResizeHandle(width: $settings.sidebarWidth)
        }
        .confirmationDialog(
            "Delete \u{201C}\(deleting?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { project in
            Button("Delete", role: .destructive) { model.deleteProject(project.id) }
        } message: { _ in
            Text("The canvas and its diagrams move to the Trash.")
        }
    }

    /// Settings on the left, a new project on the right.
    private var bottomBar: some View {
        HStack(spacing: 4) {
            Button {
                model.showingSettings.toggle()
            } label: {
                Image(systemName: "gearshape")
                    .symbolVariant(model.showingSettings ? .fill : .none)
                    .rotationEffect(.degrees(model.showingSettings ? 60 : 0))
                    .foregroundStyle(model.showingSettings ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
                    .animation(Motion.snap, value: model.showingSettings)
            }
            .help("Settings (\u{2318},)")
            .accessibilityLabel("Settings")
            .pointerStyle(.link)

            Button {
                created += 1
                model.newProject()
            } label: {
                Label("New Project", systemImage: "plus")
                    .symbolEffect(.bounce, value: created)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .frame(height: 28)
                    .contentShape(.rect)
            }
            .pointerStyle(.link)
        }
        .buttonStyle(PressableStyle())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Sits above the sidebar's bottom bar while a newer version is out. Clicking it opens the page
/// the update is downloaded from; the cross hides it until the version after. It is a tinted
/// patch, not glass: the sidebar it sits on is already glass.
private struct UpdateNotice: View {
    @Environment(AppModel.self) private var model
    let update: AppUpdate
    @State private var landed = false

    var body: some View {
        HStack(spacing: 0) {
            Button { model.openUpdate() } label: {
                // The arrow gives way first in a narrow sidebar, so the words are never cut short.
                ViewThatFits(in: .horizontal) {
                    label(withArrow: true)
                    label(withArrow: false)
                }
                .padding(.leading, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .help("Open the download page for Delineate \(update.version)")
            .accessibilityLabel("Delineate \(update.version) is available. Open the download page.")

            Button("Not Now", systemImage: "xmark") { model.skipUpdate() }
                .labelStyle(.iconOnly)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(.rect)
                .foregroundStyle(.secondary)
                .help("Hide until the next version")
                .padding(.trailing, 4)
        }
        .buttonStyle(PressableStyle())
        .pointerStyle(.link)
        .background(Color.indigo.opacity(0.13), in: .rect(cornerRadius: 12))
        .onAppear { landed = true }
    }

    private func label(withArrow: Bool) -> some View {
        HStack(spacing: 8) {
            if withArrow {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.indigo)
                    .symbolEffect(.bounce, value: landed)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Update available")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                Text("Get Delineate \(update.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .fixedSize()
        }
    }
}

/// The sidebar's trailing edge. A wide strip to grab, with a line that lights up under the
/// pointer and brightens while dragging, so the edge is easy to find and obviously live.
private struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var hovering = false
    @State private var startWidth: Double?

    private var active: Bool { hovering || startWidth != nil }

    var body: some View {
        Color.clear
            .frame(width: 14)
            .contentShape(.rect)
            .overlay(alignment: .trailing) {
                Capsule()
                    .fill(Color.indigo)
                    .frame(width: startWidth != nil ? 3 : 2)
                    .padding(.vertical, 12)
                    .shadow(color: .indigo.opacity(startWidth != nil ? 0.8 : 0.5), radius: startWidth != nil ? 7 : 4)
                    .opacity(active ? 1 : 0)
                    .scaleEffect(y: active ? 1 : 0.35)
                    .animation(Motion.reduced ? nil : Motion.snap, value: active)
                    .animation(Motion.reduced ? nil : Motion.snap, value: startWidth != nil)
            }
            .onHover { hovering = $0 }
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startWidth ?? width
                        startWidth = start
                        let range = AppSettings.sidebarWidths
                        width = min(max(start + drag.translation.width, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in startWidth = nil }
            )
            .accessibilityLabel("Resize sidebar")
    }
}

private struct ProjectRow: View {
    let project: Project
    /// Claude is drawing something in this project, whether or not it is the one on screen.
    let isDrawing: Bool
    let isRenaming: Bool
    let finish: (String?) -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        if isRenaming {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain)
                .focused($focused)
                .onAppear {
                    draft = project.name
                    focused = true
                }
                .onSubmit { finish(draft) }
                .onExitCommand { finish(nil) }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { finish(draft) }
                }
        } else {
            // No icon: every row would carry the same one. A project that is being drawn says so
            // in its own name, which shimmers with colour until the work is done.
            WorkingText(text: project.name, isWorking: isDrawing)
                .badge(project.blocks.count > 1 ? Text("\(project.blocks.count)") : nil)
        }
    }
}

/// A line of text that shimmers with colour while something is being worked on, and is plain
/// text otherwise. Used instead of a spinner where there is no room, or no need, for one.
struct WorkingText: View {
    let text: String
    let isWorking: Bool

    var body: some View {
        TimelineView(.animation(paused: !isWorking || Motion.reduced)) { context in
            let cycle = 1.8
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
            Text(text)
                .lineLimit(1)
                .foregroundStyle(isWorking ? AnyShapeStyle(shimmer(phase)) : AnyShapeStyle(.primary))
        }
        .animation(Motion.smooth, value: isWorking)
        .accessibilityLabel(isWorking ? "\(text), drawing" : text)
    }

    /// A band of colour travelling left to right across the text.
    private func shimmer(_ phase: Double) -> LinearGradient {
        let centre = -0.4 + phase * 1.8
        return LinearGradient(
            stops: [
                .init(color: .primary.opacity(0.55), location: 0),
                .init(color: .indigo, location: 0.3),
                .init(color: .pink, location: 0.5),
                .init(color: .orange, location: 0.7),
                .init(color: .primary.opacity(0.55), location: 1),
            ],
            startPoint: UnitPoint(x: centre - 0.6, y: 0.5),
            endPoint: UnitPoint(x: centre + 0.6, y: 0.5)
        )
    }
}

/// Buttons that give a little under the pointer, the same way the canvas's buttons do.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(Motion.snap, value: configuration.isPressed)
    }
}

// MARK: Completion wave

/// One pass of the wave over one diagram's card.
struct CompletionWave: Identifiable {
    /// How long the lens takes to cross the card. The edge glow that follows belongs to the
    /// card itself, in the canvas page, and outlasts this.
    static let duration = 1.25

    /// A diagram card's frame in the canvas's own coordinates, measured from its top-left corner.
    struct Card {
        var frame: CGRect
        var corner: CGFloat

        /// Reads the frame the canvas page reports with a finished drawing.
        init?(_ value: Any?) {
            guard let value = value as? [String: Any],
                  let x = value["x"] as? Double, let y = value["y"] as? Double,
                  let width = value["width"] as? Double, let height = value["height"] as? Double,
                  width > 1, height > 1
            else { return nil }
            frame = CGRect(x: x, y: y, width: width, height: height)
            corner = CGFloat(value["corner"] as? Double ?? 16)
        }
    }

    let id = UUID()
    /// The canvas as it was when the wave began.
    let image: NSImage
    let card: Card
    let started: Date
}

/// Draws the wave over the canvas. It is clear everywhere except on the card, and there only
/// where the front is passing or the edges are glowing, so the live canvas stays in view.
private struct CompletionWaveView: View {
    let wave: CompletionWave

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation) { context in
                CompletionWaveFrame(wave: wave, size: proxy.size, elapsed: context.date.timeIntervalSince(wave.started))
            }
        }
    }
}

/// The wave at one moment, `elapsed` seconds after it began.
struct CompletionWaveFrame: View {
    let wave: CompletionWave
    let size: CGSize
    let elapsed: Double

    var body: some View {
        let card = wave.card.frame
        let sweep = min(max(elapsed / 1.15, 0), 1)
        let travelled = 1 - pow(1 - sweep, 2.2) // quick off the top edge, easing to the bottom
        // The lens is sized to the card, so it reads the same on a thumbnail-sized diagram and
        // on a full-height prototype.
        let width = min(max(card.height * 0.16, 28), 120)
        let amplitude = min(max(card.height * 0.035, 6), 24)
        let front = card.minY - width * 1.6 + travelled * (card.height + width * 3.2)
        let strength = sweep < 0.75 ? 1 : max(0, 1 - (sweep - 0.75) / 0.25)

        Image(nsImage: wave.image)
            .resizable()
            .frame(width: size.width, height: size.height)
            .layerEffect(
                ShaderLibrary.completionWave(
                    .float4(card.minX, card.minY, card.width, card.height),
                    .float(wave.card.corner),
                    .float(front),
                    .float(width),
                    .float(amplitude),
                    .float(0.6),
                    .float(strength),
                    .float(elapsed)
                ),
                maxSampleOffset: CGSize(width: 64, height: 64)
            )
    }
}

// MARK: Canvas

/// Shows the pointer the canvas page asks for. The page decides (its styles say which element
/// is a button, a text field or a handle); this applies the answer through SwiftUI, which owns
/// the pointer over everything in the window, the web view included.
private struct CanvasPointer: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.pointerStyle(style)
    }

    private var style: PointerStyle {
        switch model.canvasPointer {
        case "pointer": .link
        case "text": .horizontalText
        case "grab": .grabIdle
        case "grabbing": .grabActive
        case "col-resize": .columnResize
        case "row-resize": .rowResize
        case "zoom-in": .zoomIn
        case "zoom-out": .zoomOut
        default: .default
        }
    }
}

private struct CanvasPane: View {
    @Environment(AppModel.self) private var model
    /// False for a moment after switching projects, while the canvas swaps its contents.
    @State private var settled = true

    var body: some View {
        CanvasWebView(bridge: model.canvas)
            .modifier(CanvasPointer())
            // The canvas fills the whole window, under the toolbar and under the sidebar, so the
            // glass of both has real content moving beneath it. The page is told how wide the
            // sidebar is and keeps its own contents clear of it.
            .ignoresSafeArea()
            .background {
                Color.clear.onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.safeAreaInsets.leading
                } action: { model.sidebarInset = Double($0) }
            }
            // One web view shows every project, so a switch would otherwise flash the old canvas
            // out and the new one in. It fades through instead.
            .opacity(settled ? 1 : 0)
            .onChange(of: model.selectedProjectID) {
                settled = false
                Task {
                    try? await Task.sleep(for: .milliseconds(140))
                    withAnimation(.easeOut(duration: 0.3)) { settled = true }
                }
            }
            .overlay {
                if let wave = model.wave {
                    CompletionWaveView(wave: wave)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if let notice = model.notice {
                    NoticeBanner(text: notice) { model.notice = nil }
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                ZoomControl()
                    .padding(16)
                    .opacity(model.showingSettings ? 0 : 1)
            }
            .animation(Motion.settle, value: model.notice)
    }
}

private struct ZoomControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            ZoomButton(symbol: "minus", help: "Zoom out") { model.zoom("out") }
            Button { model.zoom("actual") } label: {
                Text(model.zoom, format: .percent.precision(.fractionLength(0)))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    // The figure rolls to its new value, up or down with the zoom.
                    .contentTransition(.numericText(value: model.zoom))
                    .animation(Motion.snap, value: model.zoom)
                    .frame(width: 50, height: 30)
                    .contentShape(.rect)
            }
            .help("Actual size")
            .pointerStyle(.link)
            ZoomButton(symbol: "plus", help: "Zoom in") { model.zoom("in") }
            Divider().frame(height: 16).padding(.horizontal, 3)
            ZoomButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Zoom to fit") { model.zoom("fit") }
        }
        .buttonStyle(PressableStyle())
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

private struct ZoomButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var presses = 0

    var body: some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .symbolEffect(.bounce, value: presses)
                .frame(width: 30, height: 30)
                .contentShape(.rect)
        }
        .help(help)
        .pointerStyle(.link)
    }
}

private struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(PressableStyle())
                .foregroundStyle(.secondary)
                .pointerStyle(.link)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 24)
    }
}
