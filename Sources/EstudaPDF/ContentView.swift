import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var pomodoro: PomodoroModel

    @State private var selectedBookID: UUID?
    @State private var showingImporter = false
    @State private var showingSettings = false
    @State private var bookToRemove: Book?
    @State private var importFailures: [String] = []

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 300)
        } detail: {
            if let selectedBookID, let book = store.book(id: selectedBookID) {
                ReaderView(bookID: book.id, initialPage: book.lastPage)
                    .id(book.id)
            } else {
                LibraryView(
                    onOpen: { selectedBookID = $0 },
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
                    if selectedBookID == bookToRemove.id {
                        selectedBookID = nil
                    }
                    store.removeBook(id: bookToRemove.id)
                }
                bookToRemove = nil
            }
            Button("Cancelar", role: .cancel) { bookToRemove = nil }
        } message: {
            Text("O progresso, os marcadores e as notas de \"\(bookToRemove?.title ?? "")\" serão apagados. O arquivo PDF continua no disco.")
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
            List(selection: $selectedBookID) {
                Section {
                    Label("Biblioteca", systemImage: "books.vertical")
                        .tag(Optional<UUID>.none)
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
                        .tag(Optional(book.id))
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
                    .keyboardShortcut("o", modifiers: .command)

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
