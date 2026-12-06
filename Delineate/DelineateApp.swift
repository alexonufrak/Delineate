import SwiftUI

@main
struct DelineateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Delineate", id: "main") {
            ContentView()
                .environment(model)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings\u{2026}") { model.showingSettings.toggle() }
                    .keyboardShortcut(",")
            }
            CommandGroup(replacing: .newItem) {
                Button("New Project") { model.newProject() }
                    .keyboardShortcut("n")
                Button("New Input") { model.newInput() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(model.selectedProjectID == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom In") { model.zoom("in") }
                    .keyboardShortcut("+")
                Button("Zoom Out") { model.zoom("out") }
                    .keyboardShortcut("-")
                Button("Actual Size") { model.zoom("actual") }
                    .keyboardShortcut("0")
                Button("Zoom to Fit") { model.zoom("fit") }
                    .keyboardShortcut("9")
                Divider()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Writing to a CLI process that has already exited must not take the app down.
        signal(SIGPIPE, SIG_IGN)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.store.flush()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
