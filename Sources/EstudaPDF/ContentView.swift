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
            Text("Estes arquivos estão corrompidos, vazios ou protegidos por senha:\n"
                 + importFailures.prefix(10).joined(separator: "\n")
                 + (importFailures.count > 10 ? "\n…e mais \(importFailures.count - 10) \(importFailures.count - 10 == 1 ? "arquivo" : "arquivos")." : ""))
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
            Text("O progresso, os marcadores e as notas de \"\(bookToRemove?.title ?? "")\" serão apagados. Os cartões deste livro ficam sem origem. O arquivo PDF continua no disco.")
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
                        .font(.body.weight(.medium))
                        .tag(SidebarSelection.library)
                        .listRowBackground(rowBackground(for: .library))
                    HStack {
                        Label("Flashcards", systemImage: "rectangle.on.rectangle")
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        if store.dueFlashcardCount > 0 {
                            Text("\(store.dueFlashcardCount)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Theme.orangeDark, in: Capsule())
                                .fixedSize()
                        }
                    }
                    .tag(SidebarSelection.flashcards)
                    .listRowBackground(rowBackground(for: .flashcards))
                }

                Section {
                    ForEach(store.books) { book in
                        HStack(spacing: 10) {
                            Text(String(book.title.prefix(1)).uppercased())
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(Theme.bookColor(for: book.title),
                                            in: RoundedRectangle(cornerRadius: 7))
                            Text(book.title)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(book.studiedProgress * 100))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .padding(.vertical, 2)
                        .help("Página \(book.lastPage + 1) de \(book.totalPages)")
                        .tag(SidebarSelection.book(book.id))
                        .listRowBackground(rowBackground(for: .book(book.id)))
                        .contextMenu {
                            Button("Remover da biblioteca", role: .destructive) {
                                bookToRemove = book
                            }
                        }
                    }
                } header: {
                    Text("MEUS LIVROS")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("Adicionar PDFs", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(Theme.orange.opacity(0.55),
                                                  style: StrokeStyle(lineWidth: 1.2,
                                                                     dash: [5, 4]))
                            )
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.orange)
                    .help("Adicionar PDFs à biblioteca (⌘O)")

                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .padding(7)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Ajustes: metas e Pomodoro")
                    .accessibilityLabel("Ajustes")
                }

                PomodoroView()
            }
            .padding(12)
        }
    }

    /// Fundo laranja suave do item selecionado, como no mockup.
    private func rowBackground(for item: SidebarSelection) -> Color {
        selection == item ? Theme.orange.opacity(0.22) : Color.clear
    }
}
