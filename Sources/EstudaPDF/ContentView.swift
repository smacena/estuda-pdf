import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension Notification.Name {
    static let estudaPDFImportPDFs = Notification.Name("EstudaPDFImportPDFs")
}

enum SidebarSelection: Hashable {
    case library
    case flashcards
    case book(UUID)
}

struct ContentView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var pomodoro: PomodoroModel

    @State private var selection: SidebarSelection? = .library
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var bookToRemove: Book?
    @State private var importFailures: [String] = []

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 300)
        } detail: {
            switch selection {
            case .flashcards:
                FlashcardsView()
            case .book(let bookID):
                if let book = store.book(id: bookID) {
                    ReaderView(bookID: book.id, initialPage: book.lastPage)
                        .id(book.id)
                } else {
                    LibraryView(
                        onOpen: { selection = .book($0) },
                        onImport: { showingImporter = true }
                    )
                }
            case .library, .none:
                LibraryView(
                    onOpen: { selection = .book($0) },
                    onImport: { showingImporter = true }
                )
            }
        }
        .frame(minWidth: 1080, minHeight: 660)
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                importFailures = store.importURLs(urls)
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .alert("Alguns PDFs não foram importados",
               isPresented: Binding(get: { !importFailures.isEmpty },
                                    set: { if !$0 { importFailures = [] } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Estes arquivos estão corrompidos, vazios ou protegidos por senha:\n" + importFailures.joined(separator: "\n"))
        }
        .alert("Aviso",
               isPresented: Binding(get: { store.lastSaveError != nil },
                                    set: { if !$0 { store.clearSaveError() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.lastSaveError ?? "")
        }
        .confirmationDialog("Remover da biblioteca?",
                            isPresented: Binding(get: { bookToRemove != nil },
                                                 set: { if !$0 { bookToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remover", role: .destructive) {
                if let bookToRemove {
                    if selection == .book(bookToRemove.id) {
                        selection = .library
                    }
                    store.removeBook(id: bookToRemove.id)
                }
                bookToRemove = nil
            }
            Button("Cancelar", role: .cancel) { bookToRemove = nil }
        } message: {
            Text("O progresso, os marcadores e as notas de \"\(bookToRemove?.title ?? "")\" serão apagados. O arquivo PDF continua no disco.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .estudaPDFImportPDFs)) { _ in
            showingImporter = true
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.willTerminateNotification)) { _ in
            // Credita o foco decorrido e grava tudo antes de encerrar.
            pomodoro.creditElapsedOnTerminate()
            store.flushSave()
        }
        .onAppear {
            let settings = store.data.settings
            pomodoro.configure(focusMinutes: settings.focusMinutes,
                               breakMinutes: settings.breakMinutes)
            pomodoro.onFocusCompleted = { minutes in
                store.addMinutes(minutes)
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section {
                    Label("Biblioteca", systemImage: "books.vertical")
                        .tag(SidebarSelection.library)
                    HStack {
                        Label("Flashcards", systemImage: "rectangle.on.rectangle")
                        Spacer()
                        if store.dueFlashcardCount > 0 {
                            Text("\(store.dueFlashcardCount)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.25), in: Capsule())
                        }
                    }
                    .tag(SidebarSelection.flashcards)
                }

                Section("Meus cursos") {
                    ForEach(store.books) { book in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title)
                                .lineLimit(2)
                            HStack(spacing: 8) {
                                ProgressView(value: book.studiedProgress)
                                    .frame(width: 70)
                                Text("\(Int(book.studiedProgress * 100))% • pág. \(book.lastPage + 1)/\(book.totalPages)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                        .tag(SidebarSelection.book(book.id))
                        .contextMenu {
                            Button("Remover da biblioteca", role: .destructive) {
                                bookToRemove = book
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            VStack(spacing: 10) {
                PomodoroView()

                HStack {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("Adicionar PDFs", systemImage: "plus")
                    }
                    Spacer()

                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .help("Ajustes: metas e Pomodoro")
                }
                .buttonStyle(.borderless)
            }
            .padding(12)
        }
    }
}
