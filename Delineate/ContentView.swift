import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 224, max: 320)
        } detail: {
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
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.smooth(duration: 0.3), value: model.selectedProject == nil)
        .frame(minWidth: 860, minHeight: 540)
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

        List(selection: $model.selectedProjectID) {
            Section("Projects") {
                ForEach(model.store.projects) { project in
                    ProjectRow(project: project, isDrawing: model.isDrawing(project), isRenaming: renaming == project.id) { name in
                        if let name { model.rename(project.id, to: name) }
                        renaming = nil
                    }
                    .tag(project.id)
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") { renaming = project.id }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = project }
                    }
                }
            }
        }
        // Projects slide into and out of the list instead of jumping.
        .animation(.snappy(duration: 0.3), value: model.store.projects.map(\.id))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 4) {
                SettingsLink {
                    Image(systemName: "gearshape")
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .help("Settings (\u{2318},)")
                .accessibilityLabel("Settings")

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
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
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
            Label {
                Text(project.name).lineLimit(1)
            } icon: {
                ZStack {
                    if isDrawing {
                        Spinner().transition(.scale(scale: 0.6).combined(with: .opacity))
                    } else {
                        Image(systemName: "square.on.square.dashed").transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .animation(.smooth(duration: 0.25), value: isDrawing)
            }
            .badge(project.blocks.count > 1 ? Text("\(project.blocks.count)") : nil)
        }
    }
}

// MARK: Canvas

private struct CanvasPane: View {
    @Environment(AppModel.self) private var model
    /// False for a moment after switching projects, while the canvas swaps its contents.
    @State private var settled = true
    @State private var added = 0

    var body: some View {
        CanvasWebView(bridge: model.canvas)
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
            }
            .animation(.snappy(duration: 0.28), value: model.notice)
            .navigationTitle(model.selectedProject?.name ?? "")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        added += 1
                        model.newInput()
                    } label: {
                        Label("New Input", systemImage: "plus")
                            .symbolEffect(.bounce, value: added)
                    }
                        .help("Add an input to this canvas (\u{21E7}\u{2318}N)")
                }
            }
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
                    .animation(.snappy(duration: 0.25), value: model.zoom)
                    .frame(width: 50, height: 30)
                    .contentShape(.rect)
            }
            .help("Actual size")
            ZoomButton(symbol: "plus", help: "Zoom in") { model.zoom("in") }
            Divider().frame(height: 16).padding(.horizontal, 3)
            ZoomButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Zoom to fit") { model.zoom("fit") }
        }
        .buttonStyle(.plain)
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
    }
}

/// The one spinner Delineate uses for "Claude is drawing". The canvas draws the same ring in
/// CSS (`.spinner`), so work looks the same in the sidebar and on a diagram.
struct Spinner: View {
    var size: CGFloat = 12
    @State private var turning = false

    var body: some View {
        Circle()
            .stroke(Color.indigo.opacity(0.28), lineWidth: 1.6)
            .overlay {
                Circle()
                    .trim(from: 0, to: 0.25)
                    .stroke(Color.indigo, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(turning ? 360 : 0))
                    .animation(.linear(duration: 0.8).repeatForever(autoreverses: false), value: turning)
            }
            .frame(width: size, height: size)
            .onAppear { turning = true }
            .accessibilityLabel("Drawing")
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
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 24)
    }
}
