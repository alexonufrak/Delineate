import SwiftUI

/// Settings live in the main window: they take over the canvas area, with the canvas blurred
/// behind them, and leave again with Done, Escape, the gear, or by picking a project.
struct SettingsPage: View {
    @Environment(AppModel.self) private var model

    /// The checks the setup card is drawn from, each with what was found.
    private var readinessLines: [Readiness.Line] {
        model.readiness?.lines
            ?? [Readiness.Line(id: "installed", title: "Looking\u{2026}", detail: "Asking Claude Code", state: .unknown)]
    }

    var body: some View {
        @Bindable var settings = model.settings

        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.system(size: 30, weight: .bold))
                    Text("How Delineate draws, looks, finds Claude Code and stays up to date.")
                        .foregroundStyle(.secondary)
                }

                SettingsSection("Drawing", detail: "Claude reads your notes and draws from them.") {
                    SettingsRow("Model") {
                        ChoiceTiles(selection: $settings.model, choices: [
                            .init(id: "claude-opus-5-5", title: "Opus 5.5", caption: "Most capable", symbol: "sparkles"),
                            .init(id: "claude-sonnet-5-5", title: "Sonnet 5.5", caption: "Balanced", symbol: "circle.hexagongrid"),
                            .init(id: "claude-haiku-5-5", title: "Haiku 5.5", caption: "Fastest", symbol: "bolt"),
                        ])
                    }
                    SettingsRow("Effort") {
                        ChoiceTiles(selection: $settings.effort, choices: [
                            .init(id: "low", title: "Fast", caption: "Redraws soonest", symbol: "hare"),
                            .init(id: "medium", title: "Balanced", caption: "A little more thought", symbol: "dial.medium"),
                            .init(id: "high", title: "Thorough", caption: "Best for dense notes", symbol: "tortoise"),
                        ])
                    }
                    SettingsRow("Redraw after") {
                        ChoiceTiles(selection: $settings.pace, choices: [
                            .init(id: "quick", title: "Quick", caption: "A short pause", symbol: "forward"),
                            .init(id: "normal", title: "Normal", caption: "A beat after typing", symbol: "play"),
                            .init(id: "relaxed", title: "Relaxed", caption: "When you stop to think", symbol: "pause"),
                        ])
                    }
                }

                SettingsSection("Appearance") {
                    SettingsRow("Theme") {
                        ChoiceTiles(selection: $settings.appearance, choices: [
                            .init(id: "system", title: "System", caption: "Follows your Mac", symbol: "circle.lefthalf.filled"),
                            .init(id: "light", title: "Light", caption: "Always light", symbol: "sun.max"),
                            .init(id: "dark", title: "Dark", caption: "Always dark", symbol: "moon"),
                        ])
                    }
                }

                SettingsSection("Motion") {
                    Toggle(isOn: $settings.completionWave) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Completion wave").fontWeight(.medium)
                            Text("A wave of colour sweeps over a diagram when its first drawing or a prototype is finished.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .pointerStyle(.link)
                }

                SettingsSection("Claude Code", detail: "Delineate draws through the Claude Code app on this Mac.") {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(readinessLines) { line in
                            ReadinessRow(line: line)
                        }
                    }
                    .animation(Motion.settle, value: readinessLines)

                    SettingsRow("Location") {
                        HStack(spacing: 8) {
                            TextField("Found automatically", text: $settings.claudePath)
                                .textFieldStyle(.roundedBorder)
                            Button("Check Again") { model.checkReadiness() }
                                .pointerStyle(.link)
                        }
                    }
                }

                SettingsSection("Updates", detail: "New versions are published on GitHub. Delineate never installs one by itself.") {
                    UpdateRow()

                    Toggle(isOn: $settings.checksForUpdates) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Check automatically").fontWeight(.medium)
                            Text("About once a day, Delineate asks GitHub whether a newer version is out. Nothing about you or your work is sent.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .pointerStyle(.link)
                    // Turned back on: catch up now instead of at the next launch.
                    .onChange(of: settings.checksForUpdates) { _, on in
                        if on { model.checkForUpdate() }
                    }
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 84)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
        // The canvas stays where it was, blurred, so Settings reads as a layer over your work
        // and not as a different place.
        .background(.regularMaterial)
        .ignoresSafeArea(edges: .top)
        .onExitCommand { model.showingSettings = false }
        // Fresh every time Settings opens, and again as the location is typed.
        .task(id: settings.claudePath) { model.checkReadiness() }
    }
}

/// One of the Claude Code checks: found, recent enough, signed in.
private struct ReadinessRow: View {
    let line: Readiness.Line

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: line.state == .passed)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title)
                    .fontWeight(.medium)
                    .foregroundStyle(line.state == .unknown ? .secondary : .primary)
                if !line.detail.isEmpty {
                    Text(line.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch line.state {
        case .passed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .unknown: "circle.dashed"
        }
    }

    private var tint: AnyShapeStyle {
        switch line.state {
        case .passed: AnyShapeStyle(.green)
        case .failed: AnyShapeStyle(.orange)
        case .unknown: AnyShapeStyle(.tertiary)
        }
    }
}

/// Which version this copy is, whether a newer one is out, and a way to ask now.
private struct UpdateRow: View {
    @Environment(AppModel.self) private var model

    private enum Finding: Equatable {
        case available(String), newest, checking, unanswered, unchecked
    }

    private var finding: Finding {
        if let update = model.update { return .available(update.version) }
        if model.checkingForUpdate { return .checking }
        if model.updateCheckFailed { return .unanswered }
        return model.latestRelease == nil ? .unchecked : .newest
    }

    var body: some View {
        let finding = finding

        HStack(spacing: 10) {
            Image(systemName: symbol(for: finding))
                .font(.title3)
                .foregroundStyle(tint(for: finding))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: finding == .newest)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: finding))
                    .fontWeight(.medium)
                Text(detail(for: finding))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if case .available = finding {
                Button("Download") { model.openUpdate() }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .pointerStyle(.link)
                    .transition(.opacity)
            }
            Button("Check Now") { model.checkForUpdate(manual: true) }
                .disabled(model.checkingForUpdate)
                .pointerStyle(.link)
        }
        .animation(Motion.smooth, value: finding)
    }

    private func title(for finding: Finding) -> String {
        if case .available(let version) = finding { return "Delineate \(version) is available" }
        return "Delineate \(model.version)"
    }

    private func detail(for finding: Finding) -> String {
        switch finding {
        case .available: "You have \(model.version)."
        case .newest: "This is the newest version."
        case .checking: "Checking\u{2026}"
        case .unanswered: "GitHub didn\u{2019}t answer. Try again in a while."
        case .unchecked: "Not checked yet."
        }
    }

    private func symbol(for finding: Finding) -> String {
        switch finding {
        case .available: "arrow.down.circle.fill"
        case .newest: "checkmark.circle.fill"
        case .checking, .unanswered, .unchecked: "circle.dashed"
        }
    }

    private func tint(for finding: Finding) -> AnyShapeStyle {
        switch finding {
        case .available: AnyShapeStyle(Color.indigo)
        case .newest: AnyShapeStyle(.green)
        case .checking, .unanswered, .unchecked: AnyShapeStyle(.tertiary)
        }
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let content: Content

    init(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
    }
}

private struct SettingsRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            content
        }
    }
}

/// A row of tiles to pick one of a few options. The highlight slides from the old choice to
/// the new one on a spring, and the chosen tile's symbol bounces as it is picked.
private struct ChoiceTiles: View {
    struct Choice: Identifiable {
        let id: String
        let title: String
        let caption: String
        let symbol: String
    }

    @Binding var selection: String
    let choices: [Choice]
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 8) {
            ForEach(choices) { choice in
                Tile(choice: choice, isSelected: choice.id == selection, highlight: highlight) {
                    withAnimation(Motion.reduced ? nil : Motion.settle) { selection = choice.id }
                }
            }
        }
    }

    private struct Tile: View {
        let choice: Choice
        let isSelected: Bool
        let highlight: Namespace.ID
        let pick: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: pick) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .symbolVariant(isSelected ? .fill : .none)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Color.indigo) : AnyShapeStyle(.secondary))
                        .symbolEffect(.bounce, value: isSelected)
                        .frame(height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(choice.title).fontWeight(.medium)
                        Text(choice.caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(.primary.opacity(hovering && !isSelected ? 0.07 : 0.035))
                        if isSelected {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.indigo.opacity(0.14))
                                .strokeBorder(Color.indigo.opacity(0.75), lineWidth: 1.5)
                                .matchedGeometryEffect(id: "choice", in: highlight)
                        }
                    }
                }
                .contentShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(PressableStyle())
            .pointerStyle(.link)
            .onHover { hovering = $0 }
            .animation(Motion.snap, value: hovering)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}
