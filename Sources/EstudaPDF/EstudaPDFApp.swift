import SwiftUI
import AppKit

/// Recebe os arquivos que o macOS entrega ao app ("Abrir com EstudaPDF",
/// duplo clique num PDF ou Markdown). Sem isto, o Info.plist declara os tipos mas o
/// arquivo era ignorado. Os URLs ficam guardados até a ContentView aparecer
/// (na abertura pelo Finder ela ainda não existe) e também são avisados por
/// notificação para quando o app já está aberto.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var pendingOpenURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.pendingOpenURLs.append(contentsOf: urls)
        NotificationCenter.default.post(name: .estudaPDFOpenFiles, object: urls)
    }
}

@main
struct EstudaPDFApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
                Button("Adicionar PDF/MD…") {
                    NotificationCenter.default.post(name: .estudaPDFImportPDFs, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}
