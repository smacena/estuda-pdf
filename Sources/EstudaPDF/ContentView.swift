import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension UTType {
    /// Markdown: UTI declarada no Info.plist (criar-app.sh) com as
    /// extensões .md/.markdown, para importador, "Abrir com" e arrastar.
    static var markdownDocument: UTType {
        UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
    }

    static var importableDocuments: [UTType] {
        [.pdf, .markdownDocument]
    }
}

extension Notification.Name {
    static let estudaPDFImportPDFs = Notification.Name("EstudaPDFImportPDFs")
    static let estudaPDFOpenFiles = Notification.Name("EstudaPDFOpenFiles")
}

/// Diálogo único de "Remover da biblioteca" (antes duplicado na biblioteca
/// e na barra lateral). Quem chama decide o que fazer além de remover.
struct RemoveBookDialog: ViewModifier {
    @Binding var bookToRemove: Book?
    let onRemove: (Book) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Remover da biblioteca?",
            isPresented: Binding(get: { bookToRemove != nil },
                                 set: { if !$0 { bookToRemove = nil } }),
            titleVisibility: .visible) {
            Button("Remover", role: .destructive) {
                if let bookToRemove {
                    onRemove(bookToRemove)
                }
                bookToRemove = nil
            }
            Button("Cancelar", role: .cancel) { bookToRemove = nil }
        } message: {
            Text("O progresso, os marcadores e as notas de \"\(bookToRemove?.title ?? "")\" serão apagados. Os cartões deste livro ficam sem origem. O arquivo continua no disco.")
        }
    }
}

/// Folha de renomear livro, compartilhada pela biblioteca e barra lateral.
struct RenameBookSheet: View {
    let book: Book
    @Binding var draft: String
    let onSave: (Book) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Renomear livro")
                .font(.title3.weight(.bold))
            TextField("Título", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 360)
                .onSubmit {
                    if !StudyLogic.cleanedTitle(draft).isEmpty {
                        onSave(book)
                    }
                }
            // Validação na hora: diz o problema enquanto digita, e mostra
            // como o título vai ficar depois de arrumar os espaços.
            if StudyLogic.cleanedTitle(draft).isEmpty {
                Text("O título não pode ficar vazio.")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if StudyLogic.cleanedTitle(draft) != draft {
                Text("Vai ficar: \(StudyLogic.cleanedTitle(draft))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack {
                Spacer()
                Button("Cancelar") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Salvar") { onSave(book) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(StudyLogic.cleanedTitle(draft).isEmpty)
            }
        }
        .padding(22)
    }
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
    @State private var bookToRename: Book?
    @State private var renameDraft = ""
    @State private var importFailures: [String] = []
    @State private var lastExternalOpen: (paths: [String], date: Date)?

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
                    if book.isMarkdown {
                        MarkdownReaderView(
                            bookID: book.id,
                            initialSection: min(book.lastPage, max(0, book.totalPages - 1)))
                            .id(book.id)
                    } else {
                        ReaderView(bookID: book.id, initialPage: min(book.lastPage, max(0, book.totalPages - 1)))
                            .id(book.id)
                    }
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
                      allowedContentTypes: UTType.importableDocuments,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                importAndOpen(urls, openFirst: false)
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .alert("Alguns arquivos não foram importados",
               isPresented: Binding(get: { !importFailures.isEmpty },
                                    set: { if !$0 { importFailures = [] } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Estes arquivos estão corrompidos, vazios, protegidos por senha ou grandes demais:\n"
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
        .modifier(RemoveBookDialog(bookToRemove: $bookToRemove) { book in
            if selection == .book(book.id) {
                selection = .library
            }
            store.removeBook(id: book.id)
        })
        .sheet(item: $bookToRename) { book in
            RenameBookSheet(book: book, draft: $renameDraft,
                            onSave: { book in
                                store.renameBook(id: book.id, title: renameDraft)
                                bookToRename = nil
                            },
                            onCancel: { bookToRename = nil })
        }
        .onReceive(NotificationCenter.default.publisher(for: .estudaPDFImportPDFs)) { _ in
            showingImporter = true
        }
        .onOpenURL { url in
            importExternalFiles([url])
        }
        .onReceive(NotificationCenter.default.publisher(for: .estudaPDFOpenFiles)) { note in
            if let urls = note.object as? [URL] {
                importExternalFiles(urls)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .overlay(alignment: .bottom) {
            if store.isImporting, let progress = store.importProgress {
                // Ilusão do trabalho + espera com prazo: etapa atual, nome
                // do arquivo, barra com a fração real e quantos faltam.
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(progress.label)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 12)
                        Text("\(Int(progress.fraction * 100))%")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ThinProgressBar(fraction: progress.fraction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(width: 460)
                .background(.regularMaterial,
                            in: RoundedRectangle(cornerRadius: 14))
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                .padding(.bottom, 16)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(progress.label)
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.willTerminateNotification)) { _ in
            // Credita o foco decorrido e grava tudo antes de encerrar.
            pomodoro.creditElapsedOnTerminate()
            store.flushSaveAndWait()
        }
        .onAppear {
            let settings = store.data.settings
            pomodoro.configure(focusMinutes: settings.focusMinutes,
                               breakMinutes: settings.breakMinutes,
                               requireActivity: settings.requireActivityForMinutes,
                               idleThresholdSeconds: settings.idleThresholdSeconds)
            pomodoro.onFocusCompleted = { minutes in
                store.addMinutes(minutes)
            }
            // Arquivos entregues pelo Finder antes de a janela existir.
            if !AppDelegate.pendingOpenURLs.isEmpty {
                let pending = AppDelegate.pendingOpenURLs
                AppDelegate.pendingOpenURLs = []
                importExternalFiles(pending)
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
                        .help("\(book.unitNameCapitalized) \(min(book.lastPage + 1, max(book.totalPages, 1))) de \(book.totalPages)")
                        .tag(SidebarSelection.book(book.id))
                        .listRowBackground(rowBackground(for: .book(book.id)))
                        .contextMenu {
                            Button("Renomear…") {
                                renameDraft = book.title
                                bookToRename = book
                            }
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
                        Label("Adicionar PDF/MD", systemImage: "plus.circle")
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
                    .help("Adicionar PDFs e Markdown à biblioteca (⌘O)")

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

    /// Importa pela mesma via do botão e, se pedido, abre o primeiro livro.
    private func importAndOpen(_ urls: [URL], openFirst: Bool) {
        store.importURLs(urls) { failures, firstBookID in
            importFailures = failures
            if openFirst, let firstBookID {
                selection = .book(firstBookID)
            }
        }
    }

    /// "Abrir com EstudaPDF" / duplo clique: importa (sem duplicar se já
    /// existir) e abre o livro. A entrega pode vir duas vezes (onOpenURL e
    /// delegate); a repetição imediata dos mesmos caminhos é ignorada.
    private func importExternalFiles(_ urls: [URL]) {
        let documents = urls.filter {
            BookKind.forFileExtension($0.pathExtension) != nil
        }
        guard !documents.isEmpty else { return }
        let paths = documents.map(\.path).sorted()
        if let last = lastExternalOpen, last.paths == paths,
           Date().timeIntervalSince(last.date) < 3 {
            return
        }
        lastExternalOpen = (paths, Date())
        AppDelegate.pendingOpenURLs = []
        importAndOpen(documents, openFirst: true)
    }

    /// Arrastar PDF/Markdown para a janela importa e abre o primeiro.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier,
                              options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    DispatchQueue.main.async { urls.append(url) }
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            importExternalFiles(urls)
        }
        return true
    }

    /// Fundo laranja suave do item selecionado, como no mockup.
    private func rowBackground(for item: SidebarSelection) -> Color {
        selection == item ? Theme.orange.opacity(0.22) : Color.clear
    }
}
