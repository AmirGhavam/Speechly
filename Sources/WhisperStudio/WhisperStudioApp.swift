import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows, let window = sender.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
            return false
        }
        return true
    }
}

@main
struct WhisperStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // `@State` is a macro whose plugin only ships with full Xcode; a plain State value works everywhere.
    private let stateBox = State(initialValue: AppState())
    private var state: AppState { stateBox.wrappedValue }

    var body: some Scene {
        WindowGroup("Speechly") {
            MainView()
                .environment(state)
                .frame(minWidth: 860, minHeight: 600)
                .task { state.startUp() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Media…") { state.chooseInput() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Run") {
                Button(state.mode == .stt ? "Start Transcription" : "Generate Speech") { state.start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!state.canStart)
                Button("Cancel") { state.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!state.isRunning)
            }
        }
    }
}
