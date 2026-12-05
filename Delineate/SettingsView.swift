import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var located: String?

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            Section {
                Picker("Model", selection: $settings.model) {
                    ForEach(AppSettings.models, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Effort", selection: $settings.effort) {
                    ForEach(AppSettings.efforts, id: \.id) { Text($0.name).tag($0.id) }
                }
            } footer: {
                Text("Fast redraws soonest while you type. Thorough thinks longer about dense notes.")
            }

            Section {
                TextField("Claude Code location", text: $settings.claudePath, prompt: Text("Found automatically"))
            } footer: {
                if let located {
                    Label("Using \(located)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } else {
                    Label("Claude Code wasn't found. Install it, or enter the path to \u{201C}claude\u{201D}.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: settings.claudePath) {
            let override = settings.claudePath
            located = await Task.detached { ClaudeRunner.locate(override: override)?.path }.value
        }
    }
}
