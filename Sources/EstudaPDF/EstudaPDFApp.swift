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
        }
        .windowResizability(.contentMinSize)
    }
}
