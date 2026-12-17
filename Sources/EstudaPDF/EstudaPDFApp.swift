import SwiftUI

@main
struct EstudaPDFApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var pomodoro = PomodoroModel()

    var body: some Scene {
        Window("EstudaPDF", id: "main") {
            ContentView()
                .environmentObject(store)
                .environmentObject(pomodoro)
                .tint(Theme.orange)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Adicionar PDFs…") {
                    NotificationCenter.default.post(name: .estudaPDFImportPDFs, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}
