import SwiftUI

/// The card over the canvas when Claude Code can't draw yet. It names the one thing to fix and
/// the command that fixes it, and leaves by itself once the check passes (the app checks again
/// whenever it comes back to the front). It is not modal: the canvas stays usable beneath it.
struct SetupCard: View {
    let state: SetupState

    var body: some View {
        // One container, so the padding and the glass belong to the card and not to each state
        // of it: the same card changes size while one message gives way to the next. Whoever
        // shows the card animates `state`, so its place in the window moves with its size.
        ZStack {
            switch state {
            case .problem(let problem):
                SetupProblem(problem: problem)
                    .id(problem)
                    .transition(Self.handover)
            case .ready:
                SetupReady()
                    .transition(Self.handover)
            }
        }
        .padding(22)
        .frame(width: state == .ready ? nil : 440)
        // The message on its way out keeps its size; it must not show past the shrinking card.
        .clipShape(.rect(cornerRadius: 24))
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .contain)
    }

    /// The old message is gone before the new one arrives, so the two are never read at once.
    private static let handover = AnyTransition.asymmetric(
        insertion: .opacity.animation(Motion.smooth.delay(0.12)),
        removal: .opacity.animation(.easeOut(duration: 0.1))
    )
}

private struct SetupProblem: View {
    @Environment(AppModel.self) private var model
    let problem: Readiness.Problem
    /// Counts checks that came back with the problem still there, so asking again is answered.
    @State private var stillThere = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.indigo)
                    .symbolEffect(.pulse, isActive: model.checkingReadiness && !Motion.reduced)
                    .symbolEffect(.wiggle, value: stillThere)
                Text(problem.title)
                    .font(.title3.weight(.semibold))
                Spacer(minLength: 0)
                Button("Not Now", systemImage: "xmark") { model.dismissSetup() }
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
                    .buttonStyle(PressableStyle())
                    .foregroundStyle(.secondary)
                    .help("Not now")
                    .pointerStyle(.link)
            }

            Text(problem.advice(version: model.readiness?.version))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            CommandField(command: problem.command)

            HStack(spacing: 10) {
                if problem == .notInstalled {
                    // Installed somewhere Delineate doesn't look: point it there instead.
                    Button("Already installed? Set its location\u{2026}") { model.showingSettings = true }
                        .buttonStyle(PressableStyle())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .underline()
                        .pointerStyle(.link)
                } else {
                    Text("Delineate checks again when you come back.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button("Check Again") { model.checkReadiness() }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .pointerStyle(.link)
            }
        }
        .onChange(of: model.checkingReadiness) { _, checking in
            if !checking, !Motion.reduced { stillThere += 1 }
        }
    }

    private var symbol: String {
        switch problem {
        case .notInstalled: "arrow.down.circle.fill"
        case .outdated: "arrow.up.circle.fill"
        case .notSignedIn: "person.crop.circle.fill"
        }
    }
}

/// A Terminal command to select or copy.
private struct CommandField: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(size: 12.5, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button(action: copy) {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption.weight(.medium))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(height: 26)
                    .padding(.horizontal, 6)
                    .contentShape(.rect)
            }
            .buttonStyle(PressableStyle())
            .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            .pointerStyle(.link)
            .animation(Motion.snap, value: copied)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(.primary.opacity(0.07), in: .rect(cornerRadius: 10))
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .milliseconds(1600))
            copied = false
        }
    }
}

/// Shown for a moment once the problem is gone.
private struct SetupReady: View {
    @State private var landed = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
                .symbolEffect(.bounce, value: landed)
            Text("Claude Code is ready")
                .font(.title3.weight(.semibold))
        }
        .onAppear { landed = true }
    }
}
