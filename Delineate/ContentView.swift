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
            } else {
                ContentUnavailableView {
                    Label("No Project", systemImage: "rectangle.dashed")
                } description: {
                    Text("Each project is its own canvas.")
                } actions: {
                    Button("New Project") { model.newProject() }
                }
            }
        }
        .frame(minWidth: 860, minHeight: 540)
    }
}

// MARK: Sidebar

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: UUID?
    @State private var deleting: Project?

    var body: some View {
        @Bindable var model = model

        List(selection: $model.selectedProjectID) {
            Section("Projects") {
                ForEach(model.store.projects) { project in
                    ProjectRow(project: project, isRenaming: renaming == project.id) { name in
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                model.newProject()
            } label: {
                Label("New Project", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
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
                Image(systemName: "square.on.square.dashed")
            }
            .badge(project.blocks.count > 1 ? Text("\(project.blocks.count)") : nil)
        }
    }
}

// MARK: Canvas

private struct CanvasPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        CanvasWebView(bridge: model.canvas)
            // The canvas runs under the toolbar so the glass has something to refract, but not
            // under the sidebar, where inputs would be hidden.
            .ignoresSafeArea(.container, edges: .top)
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
                    Button("New Input", systemImage: "plus") { model.newInput() }
                        .help("Add an input to this canvas (\u{21E7}\u{2318}N)")
                }
            }
    }
}

private struct ZoomControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            control("minus", help: "Zoom out") { model.zoom("out") }
            Button { model.zoom("actual") } label: {
                Text(model.zoom, format: .percent.precision(.fractionLength(0)))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .frame(width: 50, height: 30)
                    .contentShape(.rect)
            }
            .help("Actual size")
            control("plus", help: "Zoom in") { model.zoom("in") }
            Divider().frame(height: 16).padding(.horizontal, 3)
            control("arrow.up.left.and.arrow.down.right", help: "Zoom to fit") { model.zoom("fit") }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func control(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30)
                .contentShape(.rect)
        }
        .help(help)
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
