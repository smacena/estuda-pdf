import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

/// Leitor de Markdown: mesmo estudo do PDF (progresso, marcadores, notas,
/// busca, flashcard da seleção, minutos com atividade, Pomodoro na barra
/// lateral), com a seção (título) no lugar da página. O texto é renderizado
/// num NSTextView a partir do parser próprio (`Markdown.swift`): HTML
/// embutido é texto literal, imagem remota não é baixada e link só abre por
/// clique, nos esquemas permitidos.
struct MarkdownReaderView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var pomodoro: PomodoroModel

    let bookID: UUID
    let initialSection: Int

    @StateObject private var controller = MarkdownTextController()
    @State private var currentSection: Int
    @State private var sectionInput: String
    @State private var resolvedURL: URL?
    @State private var isAccessing = false
    @State private var document: MarkdownDocument?
    @State private var loadErrorMessage: String?
    @State private var fileModifiedAt: Date?
    @State private var noteDraft = ""
    @State private var noteSaveWork: DispatchWorkItem?
    @State private var dwellWork: DispatchWorkItem?
    @State private var searchText = ""
    @State private var showInspector = true
    // Padrão pré-marcado: a aba do painel fica como foi deixada.
    @AppStorage("markdownInspectorTab") private var inspectorTab: InspectorTab = .outline
    @State private var sectionInputHint: String?
    @State private var sectionInputHintFor: String?
    /// False entre o documento parseado e a primeira renderização: o
    /// esqueleto aparece um ciclo antes de o texto pesado montar.
    @State private var documentReady = false
    @State private var showingRelink = false
    @State private var relinkFailed = false
    @State private var showingResetConfirm = false
    @State private var showingFlashcardSheet = false
    @State private var showingNoSelectionWarning = false
    @State private var flashcardBackDraft = ""
    @State private var flashcardSectionDraft: Int?
    @State private var fontScale: CGFloat = 1
    @State private var renderToken = 0

    private static let minuteTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    enum InspectorTab: String, CaseIterable, Identifiable {
        case outline = "Índice"
        case bookmarks = "Marcadores"
        case notes = "Notas"
        case progress = "Progresso"
        var id: String { rawValue }
    }

    init(bookID: UUID, initialSection: Int) {
        self.bookID = bookID
        self.initialSection = initialSection
        _currentSection = State(initialValue: initialSection)
        _sectionInput = State(initialValue: "\(initialSection + 1)")
    }

    private var book: Book? { store.book(id: bookID) }
    private var sectionCount: Int { document?.sections.count ?? book?.totalPages ?? 0 }

    var body: some View {
        Group {
            if let book, resolvedURL != nil {
                reader(book: book)
            } else if let book {
                missingFileView(book: book)
            } else {
                Text("Livro não encontrado.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            openResolvedFile()
            store.touchOpened(id: bookID)
            noteDraft = store.noteText(id: bookID, page: currentSection)
        }
        .onDisappear {
            noteSaveWork?.cancel()
            dwellWork?.cancel()
            saveNoteDraft()
            store.savePosition(id: bookID, page: currentSection)
            stopAccessing()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.willTerminateNotification)) { _ in
            noteSaveWork?.cancel()
            saveNoteDraft()
            store.savePosition(id: bookID, page: currentSection)
            store.flushSaveAndWait()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            // Editou o MD em outro app? Relê sem perder progresso/notas.
            reloadIfFileChanged()
            if document != nil {
                scheduleStudiedVisit(section: currentSection)
            }
        }
        .onReceive(Self.minuteTimer) { _ in
            let pomodoroCounting = pomodoro.isRunning && pomodoro.phase == .focus
            let settings = store.data.settings
            if StudyLogic.shouldCreditMinute(
                idleSeconds: UserInputActivity.secondsSinceLastInput(),
                thresholdSeconds: Double(settings.idleThresholdSeconds),
                requireActivity: settings.requireActivityForMinutes,
                appActive: NSApp.isActive,
                pomodoroCounting: pomodoroCounting,
                documentLoaded: resolvedURL != nil && document != nil) {
                store.addMinutes(1)
            }
        }
        .onChange(of: noteDraft) { _ in
            noteSaveWork?.cancel()
            let work = DispatchWorkItem { saveNoteDraft() }
            noteSaveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }
        .fileImporter(isPresented: $showingRelink,
                      allowedContentTypes: [.markdownDocument],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                stopAccessing()
                store.relinkBook(id: bookID, to: url) { success in
                    if !success {
                        relinkFailed = true
                    }
                    openResolvedFile()
                }
            }
        }
        .alert("Não consegui relocalizar o arquivo", isPresented: $relinkFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("O arquivo escolhido não pôde ser aberto como Markdown (vazio ou grande demais). Escolha o arquivo original.")
        }
        .alert("Nada selecionado", isPresented: $showingNoSelectionWarning) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Selecione um trecho do texto e clique em \"Criar flashcard\" de novo.")
        }
        .sheet(isPresented: $showingFlashcardSheet,
               onDismiss: { controller.clearSelection() }) {
            FlashcardEditorView(
                title: "Novo flashcard",
                books: store.data.books,
                initialFront: "",
                initialBack: flashcardBackDraft,
                initialBookID: bookID,
                initialPage: flashcardSectionDraft
            ) { front, back, cardBookID, page in
                store.addFlashcard(bookID: cardBookID, front: front, back: back, page: page)
                controller.clearSelection()
            }
        }
    }

    // MARK: - Leitor

    private func reader(book: Book) -> some View {
        HSplitView {
            VStack(spacing: 0) {
                header(book: book)
                Divider()
                ZStack {
                    if let document, let url = resolvedURL, documentReady {
                        MarkdownTextView(
                            document: document,
                            baseDirectory: url.deletingLastPathComponent(),
                            fontScale: fontScale,
                            renderToken: renderToken,
                            initialSection: currentSection,
                            controller: controller,
                            onSectionChange: { section in
                                handleSectionChange(section)
                            },
                            onAnchor: { anchor in
                                jumpToAnchor(anchor)
                            })
                    } else if let loadErrorMessage {
                        loadErrorView(message: loadErrorMessage)
                    } else {
                        // Esqueleto na forma do texto + etapa escrita.
                        ReaderSkeletonView(
                            caption: "Lendo e formatando \(book.title)…")
                    }
                }
            }
            .frame(minWidth: 460)

            if showInspector {
                inspector(book: book)
                    .frame(width: 280)
            }
        }
    }

    private func loadErrorView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Seu progresso, marcadores e notas estão salvos. Se o arquivo foi substituído, aponte onde está a versão boa.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Localizar outro arquivo…") {
                showingRelink = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func header(book: Book) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Markdown • Seção \(currentSection + 1) de \(max(sectionCount, 1)) • \(Int(book.studiedProgress * 100))% estudado")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    store.toggleStudied(id: bookID, page: currentSection)
                } label: {
                    Label(book.isStudied(currentSection) ? "Estudada" : "Marcar estudada",
                          systemImage: book.isStudied(currentSection)
                              ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .tint(book.isStudied(currentSection) ? Theme.orange : nil)
                .keyboardShortcut("d", modifiers: .command)
                .help("Marcar/desmarcar esta seção como estudada (⌘D)")

                Button {
                    prepareFlashcard()
                } label: {
                    Label("Criar flashcard", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.bordered)
                .help("Cria um flashcard a partir do texto selecionado")

                Button {
                    store.toggleBookmark(id: bookID, page: currentSection)
                } label: {
                    Image(systemName: book.bookmarks.contains(where: { $0.page == currentSection })
                          ? "bookmark.fill" : "bookmark")
                }
                .keyboardShortcut("b", modifiers: .command)
                .help("Marcar/desmarcar esta seção (⌘B)")
                .accessibilityLabel("Marcar ou desmarcar esta seção")

                Button {
                    reloadFromDisk()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reler o arquivo do disco (se você editou o Markdown fora do app)")
                .accessibilityLabel("Reler arquivo do disco")

                Button {
                    showInspector.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .help("Mostrar/ocultar painel lateral")
                .accessibilityLabel("Mostrar ou ocultar painel lateral")
            }

            HStack(spacing: 8) {
                Button {
                    controller.goTo(section: currentSection - 1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(currentSection <= 0)
                .accessibilityLabel("Seção anterior")

                TextField("Seção", text: $sectionInput)
                    .frame(width: 52)
                    .multilineTextAlignment(.center)
                    .onSubmit {
                        // Postel: "seção 3", " 3 " e "3/20" valem; fora do
                        // intervalo vai ao extremo e avisa na hora.
                        switch StudyLogic.parsePageInput(sectionInput,
                                                         totalPages: sectionCount) {
                        case .value(let value):
                            controller.goTo(section: value - 1)
                            sectionInput = "\(value)"
                        case .clamped(let value, let requested):
                            controller.goTo(section: value - 1)
                            sectionInput = "\(value)"
                            sectionInputHint = "Só vai até \(sectionCount): fui para a seção \(value) (você pediu \(requested))."
                            sectionInputHintFor = sectionInput
                        case .invalid:
                            sectionInput = "\(currentSection + 1)"
                            sectionInputHint = "Digite o número da seção (1 a \(max(sectionCount, 1)))."
                            sectionInputHintFor = sectionInput
                        }
                    }

                Text("de \(sectionCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    controller.goTo(section: currentSection + 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(currentSection >= sectionCount - 1)
                .accessibilityLabel("Próxima seção")

                Divider().frame(height: 18)

                Button {
                    fontScale = max(0.7, fontScale - 0.1)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .keyboardShortcut("-", modifiers: .command)
                .accessibilityLabel("Diminuir fonte")

                Button("Ajustar") {
                    fontScale = 1
                }
                Text("\(Int((fontScale * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .leading)

                Button {
                    fontScale = min(2.0, fontScale + 0.1)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .keyboardShortcut("=", modifiers: .command)
                .accessibilityLabel("Aumentar fonte")

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Buscar no documento", text: $searchText)
                        .frame(minWidth: 80, idealWidth: 140, maxWidth: 160)
                        .accessibilityLabel("Buscar texto no documento")
                        .onSubmit { controller.search(searchText) }
                        .onChange(of: searchText) { newValue in
                            if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                                controller.clearSearch()
                            }
                        }

                    if controller.isSearching {
                        ProgressView()
                            .controlSize(.small)
                        Text("Buscando no documento…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    if !controller.isSearching, controller.searchCount == 0,
                       controller.hasSearched, !searchText.isEmpty {
                        Text("Nenhum resultado")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    if !controller.isSearching, controller.searchCount > 0 {
                        Text("\(controller.searchIndex + 1)/\(controller.searchCount)\(controller.searchTruncated ? "+" : "")")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Button {
                            controller.previousSearchResult()
                        } label: {
                            Image(systemName: "chevron.up")
                        }
                        .accessibilityLabel("Resultado anterior da busca")
                        Button {
                            controller.nextSearchResult()
                        } label: {
                            Image(systemName: "chevron.down")
                        }
                        .accessibilityLabel("Próximo resultado da busca")
                    }

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                            controller.clearSearch()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Limpar busca")
                    }
                }
            }
            .buttonStyle(.borderless)

            if let sectionInputHint, sectionInput == sectionInputHintFor {
                Text(sectionInputHint)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Painel lateral

    private func inspector(book: Book) -> some View {
        VStack(spacing: 0) {
            Picker("", selection: $inspectorTab) {
                ForEach(InspectorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            Divider()

            switch inspectorTab {
            case .outline:
                outlineList(book: book)
            case .bookmarks:
                bookmarkList(book: book)
            case .notes:
                notesPanel(book: book)
            case .progress:
                progressPanel(book: book)
            }
        }
    }

    private func outlineList(book: Book) -> some View {
        Group {
            if let document {
                List(Array(document.sections.enumerated()), id: \.offset) { index, section in
                    Button {
                        controller.goTo(section: index)
                    } label: {
                        HStack(spacing: 6) {
                            if book.isStudied(index) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.orange)
                                    .font(.caption)
                            }
                            Text(section.title)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fontWeight(index == currentSection ? .semibold : .regular)
                            Spacer()
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, CGFloat(max(0, section.level - 1)) * 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                OutlineSkeletonView()
            }
        }
    }

    private func bookmarkList(book: Book) -> some View {
        VStack(spacing: 0) {
            if book.visibleBookmarks.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bookmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Nenhum marcador ainda.\nUse ⌘B para marcar a seção atual.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List {
                    ForEach(book.visibleBookmarks) { bookmark in
                        HStack {
                            Button {
                                controller.goTo(section: bookmark.page)
                            } label: {
                                HStack {
                                    Image(systemName: "bookmark.fill")
                                        .foregroundStyle(.orange)
                                    Text(bookmark.label)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.deleteBookmark(id: bookID, bookmarkID: bookmark.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Excluir marcador")
                            .accessibilityLabel("Excluir marcador")
                        }
                    }
                }
            }
        }
    }

    private func notesPanel(book: Book) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Nota da seção \(currentSection + 1)")
                .font(.subheadline.weight(.semibold))

            TextEditor(text: $noteDraft)
                .font(.body)
                .frame(height: 130)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.35))
                )

            HStack {
                Spacer()
                Button("Salvar nota") {
                    saveNoteDraft()
                }
                .keyboardShortcut("s", modifiers: .command)
            }

            if !book.visibleNotes.isEmpty {
                Divider()
                Text("Todas as notas")
                    .font(.subheadline.weight(.semibold))
                List(book.visibleNotes) { note in
                    Button {
                        controller.goTo(section: note.page)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Seção \(note.page + 1)")
                                .font(.caption.weight(.semibold))
                            Text(note.text)
                                .font(.callout)
                                .lineLimit(2)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()
        }
        .padding(12)
    }

    private func progressPanel(book: Book) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Leitura")
                    .font(.subheadline.weight(.semibold))
                ThinProgressBar(fraction: book.readingProgress)
                Text("Até a seção \(min(book.furthestPage + 1, max(book.totalPages, 1))) de \(book.totalPages) (\(Int(book.readingProgress * 100))%)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Estudado")
                    .font(.subheadline.weight(.semibold))
                ThinProgressBar(fraction: book.studiedProgress)
                Text("\(book.visibleStudiedCount) seções marcadas (\(Int(book.studiedProgress * 100))%)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                store.markStudiedThrough(id: bookID, page: currentSection)
            } label: {
                Label("Marcar até aqui como estudado", systemImage: "checkmark.circle")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Exercícios feitos")
                        .font(.subheadline.weight(.semibold))
                    Text("\(book.exercisesDone)")
                        .font(.title3.monospacedDigit())
                }
                Spacer()
                Stepper("", value: Binding(
                    get: { book.exercisesDone },
                    set: { store.setExercisesDone(id: bookID, count: $0) }
                ), in: 0...9999)
                .labelsHidden()
            }

            Divider()

            Button(role: .destructive) {
                showingResetConfirm = true
            } label: {
                Label("Zerar progresso deste livro", systemImage: "arrow.counterclockwise")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .confirmationDialog("Zerar o progresso?",
                                isPresented: $showingResetConfirm,
                                titleVisibility: .visible) {
                Button("Zerar progresso", role: .destructive) {
                    store.resetProgress(id: bookID)
                    controller.goTo(section: 0)
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Seções estudadas, exercícios e posição de leitura serão apagados. Marcadores e notas são mantidos.")
            }

            Spacer()
        }
        .padding(12)
    }

    private func missingFileView(book: Book) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.questionmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Não encontrei o arquivo deste livro.")
                .font(.headline)
            Text(book.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Text("Seu progresso, marcadores e notas estão salvos. É só apontar onde o arquivo está agora.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Localizar arquivo…") {
                showingRelink = true
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    // MARK: - Ações

    private func handleSectionChange(_ section: Int) {
        guard section != currentSection,
              section >= 0, section < max(sectionCount, 1) else { return }
        saveNoteDraft()
        currentSection = section
        sectionInput = "\(section + 1)"
        noteDraft = store.noteText(id: bookID, page: section)
        // Posição salva na hora; a seção só conta na meta depois da
        // permanência mínima, como a página do PDF.
        store.savePosition(id: bookID, page: section)
        scheduleStudiedVisit(section: section)
    }

    private func scheduleStudiedVisit(section: Int) {
        dwellWork?.cancel()
        let work = DispatchWorkItem {
            if currentSection == section && NSApp.isActive {
                store.recordStudiedVisit(id: bookID, page: section)
            }
        }
        dwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func saveNoteDraft() {
        if noteDraft != store.noteText(id: bookID, page: currentSection) {
            store.setNote(id: bookID, page: currentSection, text: noteDraft)
        }
    }

    private func jumpToAnchor(_ anchor: String) {
        guard let document else { return }
        let target = MarkdownLinkPolicy.slug(
            anchor.removingPercentEncoding ?? anchor)
        // Casa com o título da seção ou com qualquer título dentro dela.
        for (index, section) in document.sections.enumerated() {
            if MarkdownLinkPolicy.slug(section.title) == target {
                controller.goTo(section: index)
                return
            }
            for block in section.blocks {
                if case .heading(_, let inlines) = block,
                   MarkdownLinkPolicy.slug(inlines.map(\.plainText).joined()) == target {
                    controller.goTo(section: index)
                    return
                }
            }
        }
    }

    private func prepareFlashcard() {
        let text = StudyLogic.normalizeSelectedText(controller.selectedText)
        guard !text.isEmpty else {
            showingNoSelectionWarning = true
            return
        }
        flashcardSectionDraft = currentSection
        if let book {
            flashcardBackDraft = text + "\n\n— \(book.title), seção \(currentSection + 1)"
        } else {
            flashcardBackDraft = text
        }
        showingFlashcardSheet = true
    }

    // MARK: - Arquivo

    private func openResolvedFile() {
        stopAccessing()
        guard let book, let resolved = store.resolveURLInfo(for: book) else {
            resolvedURL = nil
            return
        }
        resolvedURL = resolved.url
        isAccessing = resolved.url.startAccessingSecurityScopedResource()
        store.refreshResolvedFile(id: bookID, url: resolved.url,
                                  bookmarkIsStale: resolved.bookmarkIsStale)
        loadDocument(from: resolved.url)
    }

    private func reloadIfFileChanged() {
        guard let url = resolvedURL,
              let modified = modificationDate(of: url),
              let known = fileModifiedAt, modified != known else { return }
        loadDocument(from: url)
    }

    private func reloadFromDisk() {
        guard let url = resolvedURL else { return }
        loadDocument(from: url)
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[
            .modificationDate] as? Date
    }

    /// Lê e parseia fora da thread principal. Arquivo editado fora do app
    /// relê inteiro: progresso, notas e marcadores além do novo total de
    /// seções ficam guardados (mesmo espírito do PDF que encolhe).
    private func loadDocument(from url: URL) {
        let modified = modificationDate(of: url)
        Task.detached(priority: .userInitiated) {
            let parsed: MarkdownDocument? = {
                guard let attributes = try? FileManager.default
                        .attributesOfItem(atPath: url.path),
                      let size = attributes[.size] as? NSNumber,
                      size.intValue <= 32 * 1024 * 1024,
                      let data = try? Data(contentsOf: url),
                      let text = MarkdownParser.decodeText(data) else {
                    return nil
                }
                return MarkdownParser.parse(text)
            }()
            await MainActor.run {
                fileModifiedAt = modified
                guard let parsed else {
                    loadErrorMessage = "Não consegui ler este arquivo Markdown."
                    return
                }
                loadErrorMessage = nil
                let firstLoad = document == nil
                document = parsed
                renderToken += 1
                if firstLoad {
                    // Deixa o esqueleto pintar antes da renderização
                    // pesada do texto: o clique já respondeu na tela.
                    documentReady = false
                    DispatchQueue.main.async { documentReady = true }
                } else {
                    documentReady = true
                }
                store.refreshResolvedFile(id: bookID, url: url,
                                          bookmarkIsStale: false,
                                          knownTotalPages: parsed.sections.count)
                // Seção atual pode ter sumido numa edição: limita sem apagar
                // o que estava guardado além dela.
                let clamped = min(currentSection, max(0, parsed.sections.count - 1))
                if clamped != currentSection {
                    currentSection = clamped
                    sectionInput = "\(clamped + 1)"
                    noteDraft = store.noteText(id: bookID, page: clamped)
                }
                controller.clearSearch()
                searchText = ""
                scheduleStudiedVisit(section: currentSection)
            }
        }
    }

    private func stopAccessing() {
        if isAccessing, let url = resolvedURL {
            url.stopAccessingSecurityScopedResource()
        }
        isAccessing = false
    }
}

// MARK: - Controle do texto (busca, navegação, seleção)

final class MarkdownTextController: ObservableObject {
    @Published private(set) var searchCount = 0
    @Published private(set) var searchIndex = 0
    @Published private(set) var searchTruncated = false
    @Published private(set) var hasSearched = false
    @Published private(set) var isSearching = false
    /// Busca nova invalida o resultado da anterior que ainda estiver voando.
    private var searchToken = 0

    weak var textView: NSTextView?
    var sectionRanges: [NSRange] = []
    /// Fórmulas renderizadas (anexo + LaTeX original) para busca/seleção.
    var formulas: [RenderedFormula] = []
    private var searchRanges: [NSRange] = []
    var onSectionChange: ((Int) -> Void)?

    var selectedText: String {
        guard let textView, textView.selectedRange.length > 0 else { return "" }
        return FormulaText.expandSelection(textView.string,
                                           range: textView.selectedRange,
                                           formulas: formulas)
    }

    func clearSelection() {
        guard let textView else { return }
        textView.setSelectedRange(NSRange(location: textView.selectedRange.location,
                                          length: 0))
    }

    func goTo(section: Int) {
        guard let textView, section >= 0, section < sectionRanges.count,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }
        let range = sectionRanges[section]
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range,
                                                  actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        let targetY = max(0, rect.minY + textView.textContainerOrigin.y - 10)
        if let scrollView = textView.enclosingScrollView {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        onSectionChange?(section)
    }

    func search(_ query: String) {
        guard let textView else { return }
        // Fora da thread principal: documento grande não congela a tela
        // no Enter da busca. Texto e fórmulas são valores, viajam seguros.
        let text = textView.string
        let formulasSnapshot = formulas
        searchToken += 1
        let token = searchToken
        isSearching = true
        hasSearched = false
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = FormulaText.searchRanges(of: query, in: text,
                                                  formulas: formulasSnapshot)
            await MainActor.run {
                guard let self, token == self.searchToken else { return }
                self.isSearching = false
                self.searchRanges = result.ranges
                self.searchTruncated = result.truncated
                self.searchCount = result.ranges.count
                self.searchIndex = 0
                self.hasSearched = true
                self.highlightSearch()
                if let first = self.searchRanges.first {
                    self.scrollTo(range: first)
                }
            }
        }
    }

    func nextSearchResult() {
        guard !searchRanges.isEmpty else { return }
        searchIndex = (searchIndex + 1) % searchRanges.count
        highlightSearch()
        scrollTo(range: searchRanges[searchIndex])
    }

    func previousSearchResult() {
        guard !searchRanges.isEmpty else { return }
        searchIndex = (searchIndex - 1 + searchRanges.count) % searchRanges.count
        highlightSearch()
        scrollTo(range: searchRanges[searchIndex])
    }

    func clearSearch() {
        searchToken += 1
        isSearching = false
        searchRanges = []
        searchCount = 0
        searchIndex = 0
        searchTruncated = false
        hasSearched = false
        highlightSearch()
    }

    /// Depois de renderizar de novo (fonte maior/menor), os destaques
    /// temporários somem: reaplica nos mesmos ranges.
    func reapplySearchHighlights() {
        highlightSearch()
    }

    private func highlightSearch() {
        guard let textView, let layoutManager = textView.layoutManager else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        layoutManager.removeTemporaryAttribute(.backgroundColor,
                                               forCharacterRange: full)
        for (index, range) in searchRanges.enumerated()
        where range.location >= 0
            && range.location + range.length <= full.length {
            let color = index == searchIndex
                ? NSColor.systemOrange.withAlphaComponent(0.55)
                : NSColor.systemYellow.withAlphaComponent(0.45)
            layoutManager.addTemporaryAttribute(.backgroundColor, value: color,
                                                forCharacterRange: range)
        }
    }

    private func scrollTo(range: NSRange) {
        guard let textView else { return }
        textView.scrollRangeToVisible(range)
        // Rolar pode ter mudado a seção do topo: avisa a tela.
        reportSectionAtTop()
    }

    /// Seção do primeiro caractere visível no topo da rolagem.
    func reportSectionAtTop() {
        guard let textView, let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              !sectionRanges.isEmpty else { return }
        let point = NSPoint(
            x: 4,
            y: textView.visibleRect.minY - textView.textContainerOrigin.y + 6)
        let charIndex = layoutManager.characterIndex(
            for: point, in: container,
            fractionOfDistanceBetweenInsertionPoints: nil)
        var section = 0
        for (index, range) in sectionRanges.enumerated() where range.location <= charIndex {
            section = index
        }
        onSectionChange?(section)
    }
}

/// NSTextView que copia fórmula como LaTeX original: selecionar um trecho
/// com fórmula e dar ⌘C leva `$x^2$` no texto, não só a imagem.
private final class MarkdownNSTextView: NSTextView {
    weak var controller: MarkdownTextController?

    override func copy(_ sender: Any?) {
        guard let controller, selectedRange.length > 0,
              controller.formulas.contains(where: {
                  NSIntersectionRange($0.range, selectedRange).length > 0
              }) else {
            super.copy(sender)
            return
        }
        let expanded = FormulaText.expandSelection(
            string, range: selectedRange, formulas: controller.formulas)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(expanded, forType: .string)
    }
}

// MARK: - NSTextView com o documento renderizado

private struct MarkdownTextView: NSViewRepresentable {
    let document: MarkdownDocument
    let baseDirectory: URL
    let fontScale: CGFloat
    let renderToken: Int
    let initialSection: Int
    let controller: MarkdownTextController
    let onSectionChange: (Int) -> Void
    let onAnchor: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, onAnchor: onAnchor)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = MarkdownNSTextView(
            frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        textView.controller = controller
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.allowsUndo = false
        textView.usesFindBar = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 30, height: 24)
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        if let container = textView.textContainer {
            container.widthTracksTextView = true
            container.containerSize = NSSize(
                width: 600, height: CGFloat.greatestFiniteMagnitude)
        }
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel("Conteúdo do documento Markdown")

        scrollView.documentView = textView
        controller.textView = textView
        controller.onSectionChange = onSectionChange
        context.coordinator.observeScroll(scrollView: scrollView)
        context.coordinator.render(document: document,
                                   baseDirectory: baseDirectory,
                                   fontScale: fontScale,
                                   renderToken: renderToken,
                                   scrollToSection: initialSection)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        controller.onSectionChange = onSectionChange
        context.coordinator.onAnchor = onAnchor
        context.coordinator.renderIfNeeded(document: document,
                                           baseDirectory: baseDirectory,
                                           fontScale: fontScale,
                                           renderToken: renderToken)
        context.coordinator.applyPendingInitialScroll(scrollView: scrollView)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let controller: MarkdownTextController
        var onAnchor: (String) -> Void
        private var lastRenderKey: String?
        private var scrollObserver: NSObjectProtocol?
        private var pendingInitialSection: Int?

        init(controller: MarkdownTextController, onAnchor: @escaping (String) -> Void) {
            self.controller = controller
            self.onAnchor = onAnchor
        }

        func observeScroll(scrollView: NSScrollView) {
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main) { [weak self] _ in
                self?.controller.reportSectionAtTop()
            }
        }

        func stopObserving() {
            pendingRender?.cancel()
            pendingRender = nil
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
            }
            scrollObserver = nil
        }

        private var pendingRender: DispatchWorkItem?

        func renderIfNeeded(document: MarkdownDocument, baseDirectory: URL,
                            fontScale: CGFloat, renderToken: Int) {
            let key = "\(renderToken)-\(fontScale)-\(baseDirectory.path)"
            guard key != lastRenderKey else { return }
            // Cliques rápidos de zoom coalescem numa renderização só: o
            // percentual na tela reage na hora, o texto pesado monta uma
            // vez no tamanho final.
            pendingRender?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                // Mantém o ponto de leitura ao trocar a fonte ou reler.
                let topChar = self.topCharacterIndex()
                self.render(document: document, baseDirectory: baseDirectory,
                            fontScale: fontScale, renderToken: renderToken,
                            scrollToSection: nil)
                if let topChar, let textView = self.controller.textView,
                   topChar < (textView.string as NSString).length {
                    textView.scrollRangeToVisible(
                        NSRange(location: topChar, length: 1))
                    self.controller.reportSectionAtTop()
                }
            }
            pendingRender = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05,
                                          execute: work)
        }

        func render(document: MarkdownDocument, baseDirectory: URL,
                    fontScale: CGFloat, renderToken: Int,
                    scrollToSection: Int?) {
            guard let textView = controller.textView,
                  let storage = textView.textStorage else { return }
            lastRenderKey = "\(renderToken)-\(fontScale)-\(baseDirectory.path)"
            let renderer = MarkdownRenderer(baseDirectory: baseDirectory,
                                            fontScale: fontScale)
            let (attributed, sectionRanges) = renderer.render(document)
            storage.setAttributedString(attributed)
            controller.sectionRanges = sectionRanges
            controller.formulas = Self.extractFormulas(from: storage)
            if let layoutManager = textView.layoutManager,
               let container = textView.textContainer {
                layoutManager.ensureLayout(for: container)
            }
            controller.reapplySearchHighlights()
            if let scrollToSection, scrollToSection > 0 {
                // A janela pode ainda não ter tamanho (primeira exibição):
                // guarda para rolar no primeiro update com bounds reais.
                pendingInitialSection = min(scrollToSection,
                                            max(0, sectionRanges.count - 1))
                controller.goTo(section: pendingInitialSection ?? 0)
            }
        }

        private static func extractFormulas(
            from storage: NSTextStorage) -> [RenderedFormula] {
            var formulas: [RenderedFormula] = []
            storage.enumerateAttribute(
                .mathSource,
                in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let source = value as? String else { return }
                let display = storage.attribute(.mathDisplay,
                                                at: range.location,
                                                effectiveRange: nil) as? Bool
                formulas.append(RenderedFormula(range: range,
                                                source: source,
                                                display: display ?? false))
            }
            return formulas
        }

        func applyPendingInitialScroll(scrollView: NSScrollView) {
            guard let section = pendingInitialSection,
                  scrollView.bounds.height > 0 else { return }
            pendingInitialSection = nil
            controller.goTo(section: section)
        }

        private func topCharacterIndex() -> Int? {
            guard let textView = controller.textView,
                  let layoutManager = textView.layoutManager,
                  let container = textView.textContainer else { return nil }
            let point = NSPoint(
                x: 4,
                y: textView.visibleRect.minY - textView.textContainerOrigin.y + 6)
            return layoutManager.characterIndex(
                for: point, in: container,
                fractionOfDistanceBetweenInsertionPoints: nil)
        }

        /// Link só abre por clique e só nos esquemas permitidos; âncora
        /// pula para a seção; o resto é ignorado sem abrir nada.
        func textView(_ textView: NSTextView, clickedOnLink link: Any,
                      at charIndex: Int) -> Bool {
            let destination: String
            if let url = link as? URL {
                destination = url.absoluteString
            } else if let string = link as? String {
                destination = string
            } else {
                return true
            }
            switch MarkdownLinkPolicy.classify(destination) {
            case .web(let url):
                NSWorkspace.shared.open(url)
            case .anchor(let anchor):
                onAnchor(anchor)
            case .blocked:
                break
            }
            return true
        }
    }
}

// MARK: - Renderização para NSAttributedString

private struct MarkdownRenderer {
    let baseDirectory: URL
    let fontScale: CGFloat

    private var baseSize: CGFloat { 15 * fontScale }

    func render(_ document: MarkdownDocument)
        -> (text: NSAttributedString, sectionRanges: [NSRange]) {
        let result = NSMutableAttributedString()
        var sectionRanges: [NSRange] = []
        for (index, section) in document.sections.enumerated() {
            let start = result.length
            if index > 0 {
                result.append(NSAttributedString(string: "\n"))
            }
            for block in section.blocks {
                result.append(renderBlock(block, quoteDepth: 0))
            }
            sectionRanges.append(NSRange(location: start,
                                         length: result.length - start))
        }
        if result.length == 0 {
            result.append(NSAttributedString(
                string: "(documento vazio)",
                attributes: [.font: NSFont.systemFont(ofSize: baseSize),
                             .foregroundColor: NSColor.secondaryLabelColor]))
            sectionRanges = [NSRange(location: 0, length: result.length)]
        }
        return (result, sectionRanges)
    }

    private func paragraphStyle(spacingBefore: CGFloat = 0,
                                spacingAfter: CGFloat = 8,
                                headIndent: CGFloat = 0,
                                firstLineIndent: CGFloat? = nil,
                                alignment: NSTextAlignment = .natural)
        -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore * fontScale
        style.paragraphSpacing = spacingAfter * fontScale
        style.lineSpacing = 3.5 * fontScale
        style.headIndent = headIndent
        style.firstLineHeadIndent = firstLineIndent ?? headIndent
        style.alignment = alignment
        return style
    }

    private func font(size: CGFloat, bold: Bool = false, italic: Bool = false,
                      monospace: Bool = false) -> NSFont {
        let base: NSFont
        if monospace {
            base = NSFont.monospacedSystemFont(ofSize: size,
                                               weight: bold ? .semibold : .regular)
        } else {
            base = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        }
        guard italic else { return base }
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.italic)
        if bold { traits.insert(.bold) }
        let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private struct InlineStyle {
        var size: CGFloat
        var bold = false
        var italic = false
        var strikethrough = false
        var color: NSColor = .labelColor
        var linkDestination: String?
    }

    private func renderInlines(_ inlines: [MarkdownInline],
                               style: InlineStyle) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for inline in inlines {
            switch inline {
            case .text(let text):
                result.append(styledText(text, style: style))
            case .code(let code):
                var codeStyle = style
                codeStyle.color = NSColor(
                    red: 0.72, green: 0.27, blue: 0.01, alpha: 1)
                let attributed = NSMutableAttributedString(
                    string: code,
                    attributes: [
                        .font: font(size: style.size * 0.92,
                                    bold: style.bold, monospace: true),
                        .foregroundColor: codeStyle.color,
                        .backgroundColor: NSColor.secondaryLabelColor
                            .withAlphaComponent(0.14),
                    ])
                if let destination = style.linkDestination {
                    attributed.addAttribute(
                        .link, value: destination,
                        range: NSRange(location: 0, length: attributed.length))
                }
                result.append(attributed)
            case .strong(let children):
                var child = style
                child.bold = true
                result.append(renderInlines(children, style: child))
            case .emphasis(let children):
                var child = style
                child.italic = true
                result.append(renderInlines(children, style: child))
            case .strikethrough(let children):
                var child = style
                child.strikethrough = true
                result.append(renderInlines(children, style: child))
            case .link(let children, let destination):
                var child = style
                child.linkDestination = destination
                // Link bloqueado continua legível, sem cara de clicável.
                if case .blocked = MarkdownLinkPolicy.classify(destination) {
                    result.append(renderInlines(children, style: style))
                } else {
                    child.color = NSColor(red: 0.72, green: 0.27, blue: 0.01, alpha: 1)
                    result.append(renderInlines(children, style: child))
                }
            case .image(let alt, let destination):
                result.append(renderImage(alt: alt, destination: destination,
                                          style: style))
            case .math(let source, let display):
                result.append(renderMath(source: source, display: display,
                                         style: style))
            case .lineBreak:
                result.append(NSAttributedString(string: "\n"))
            }
        }
        return result
    }

    private func styledText(_ text: String, style: InlineStyle) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(size: style.size, bold: style.bold, italic: style.italic),
            .foregroundColor: style.color,
        ]
        if style.strikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let destination = style.linkDestination {
            attributes[.link] = destination
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// Fórmula desenhada como anexo alinhado à linha de base, com o
    /// LaTeX original guardado nos atributos (busca, seleção, tooltip).
    /// Fora do subconjunto do parser: texto original legível, com fundo
    /// discreto para se distinguir do texto comum.
    private func renderMath(source: String, display: Bool,
                            style: InlineStyle) -> NSAttributedString {
        let fontSize = display ? style.size * 1.12 : style.size
        guard let rendered = MathRenderer.render(
            source: source, display: display, fontSize: fontSize,
            color: style.color, maxWidth: display ? 660 : 620) else {
            var fallbackStyle = style
            fallbackStyle.color = .labelColor
            let text = NSMutableAttributedString(
                string: display ? "$$\(source)$$" : "$\(source)$",
                attributes: [
                    .font: font(size: style.size * 0.92, monospace: true),
                    .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.systemOrange
                        .withAlphaComponent(0.12),
                    .toolTip: "Fórmula fora do subconjunto suportado; "
                        + "mostrando o LaTeX original",
                ])
            if let destination = fallbackStyle.linkDestination {
                text.addAttribute(.link, value: destination,
                                  range: NSRange(location: 0,
                                                 length: text.length))
            }
            return text
        }
        let attachment = NSTextAttachment()
        attachment.image = rendered.image
        attachment.bounds = NSRect(
            x: 0, y: -rendered.descent,
            width: rendered.size.width, height: rendered.size.height)
        let attributed = NSMutableAttributedString(attachment: attachment)
        let range = NSRange(location: 0, length: attributed.length)
        attributed.addAttribute(.mathSource, value: source, range: range)
        attributed.addAttribute(.mathDisplay, value: display, range: range)
        attributed.addAttribute(
            .toolTip,
            value: display ? "$$\(source)$$" : "$\(source)$",
            range: range)
        if let destination = style.linkDestination {
            attributed.addAttribute(.link, value: destination, range: range)
        }
        return attributed
    }

    /// Imagem local relativa entra na página; remota/bloqueada/ausente vira
    /// aviso em texto. Nada é baixado, nunca.
    private func renderImage(alt: String, destination: String,
                             style: InlineStyle) -> NSAttributedString {
        func placeholder(_ note: String) -> NSAttributedString {
            var placeholderStyle = style
            placeholderStyle.color = .secondaryLabelColor
            placeholderStyle.italic = true
            let label = alt.isEmpty ? "imagem" : alt
            return styledText("[\(label) — \(note)]", style: placeholderStyle)
        }
        switch MarkdownImagePolicy.classify(destination) {
        case .remote:
            return placeholder("imagem remota não carregada")
        case .blocked:
            return placeholder("imagem não exibida")
        case .localRelative(let path):
            let url = baseDirectory.appendingPathComponent(path)
                .standardizedFileURL
            // Imagem gigante não entra na memória: teto de arquivo antes
            // de decodificar (a exibição já é limitada a 680pt).
            let fileSize = (try? FileManager.default
                .attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            guard let fileSize, fileSize.intValue <= 25 * 1024 * 1024,
                  let image = NSImage(contentsOf: url), image.size.width > 0 else {
                return placeholder("imagem não encontrada")
            }
            let maxWidth: CGFloat = 680
            var size = image.size
            if size.width > maxWidth {
                let ratio = maxWidth / size.width
                size = NSSize(width: maxWidth, height: size.height * ratio)
            }
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = NSRect(origin: .zero, size: size)
            let attributed = NSMutableAttributedString(attachment: attachment)
            if !alt.isEmpty {
                attributed.addAttribute(
                    .toolTip, value: alt,
                    range: NSRange(location: 0, length: attributed.length))
            }
            return attributed
        }
    }

    private func renderBlock(_ block: MarkdownBlock,
                             quoteDepth: Int) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let quoteIndent = CGFloat(quoteDepth) * 18
        switch block {
        case .heading(let level, let inlines):
            let sizes: [CGFloat] = [27, 22, 18.5, 16.5, 15, 14]
            let size = sizes[min(max(level, 1), 6) - 1] * fontScale
            let text = NSMutableAttributedString(attributedString: renderInlines(
                inlines,
                style: InlineStyle(size: size, bold: true,
                                   color: quoteDepth > 0
                                       ? .secondaryLabelColor : .labelColor)))
            text.append(NSAttributedString(string: "\n"))
            text.addAttribute(
                .paragraphStyle,
                value: paragraphStyle(spacingBefore: level <= 2 ? 18 : 12,
                                      spacingAfter: 8,
                                      headIndent: quoteIndent),
                range: NSRange(location: 0, length: text.length))
            result.append(text)

        case .paragraph(let inlines):
            let text = NSMutableAttributedString(attributedString: renderInlines(
                inlines,
                style: InlineStyle(size: baseSize,
                                   color: quoteDepth > 0
                                       ? .secondaryLabelColor : .labelColor)))
            text.append(NSAttributedString(string: "\n"))
            text.addAttribute(
                .paragraphStyle,
                value: paragraphStyle(headIndent: quoteIndent),
                range: NSRange(location: 0, length: text.length))
            result.append(text)

        case .list(let items):
            for item in items {
                let indent = quoteIndent + CGFloat(item.level) * 20
                let markerText: String
                if let checked = item.checked {
                    markerText = checked ? "☑  " : "☐  "
                } else {
                    markerText = "\(item.marker)  "
                }
                let line = NSMutableAttributedString()
                line.append(styledText(
                    markerText,
                    style: InlineStyle(size: baseSize, color: .secondaryLabelColor)))
                var itemStyle = InlineStyle(
                    size: baseSize,
                    color: quoteDepth > 0 ? .secondaryLabelColor : .labelColor)
                if item.checked == true {
                    itemStyle.color = .secondaryLabelColor
                    itemStyle.strikethrough = true
                }
                line.append(renderInlines(item.inlines, style: itemStyle))
                line.append(NSAttributedString(string: "\n"))
                let style = paragraphStyle(spacingAfter: 3,
                                           headIndent: indent + 20,
                                           firstLineIndent: indent)
                style.tabStops = [NSTextTab(textAlignment: .left,
                                            location: indent + 20)]
                line.addAttribute(.paragraphStyle, value: style,
                                  range: NSRange(location: 0, length: line.length))
                result.append(line)
            }
            result.append(NSAttributedString(string: "\n"))

        case .codeBlock(let language, let text):
            if let language, !language.isEmpty {
                let label = NSMutableAttributedString(attributedString: styledText(
                    language,
                    style: InlineStyle(size: baseSize * 0.78, bold: true,
                                       color: .secondaryLabelColor)))
                label.append(NSAttributedString(string: "\n"))
                label.addAttribute(
                    .paragraphStyle,
                    value: paragraphStyle(spacingBefore: 8, spacingAfter: 0,
                                          headIndent: quoteIndent + 10),
                    range: NSRange(location: 0, length: label.length))
                result.append(label)
            }
            let code = NSMutableAttributedString(
                string: text + "\n",
                attributes: [
                    .font: font(size: baseSize * 0.88, monospace: true),
                    .foregroundColor: NSColor.labelColor,
                    .backgroundColor: NSColor.secondaryLabelColor
                        .withAlphaComponent(0.12),
                ])
            code.addAttribute(
                .paragraphStyle,
                value: paragraphStyle(spacingBefore: language == nil ? 8 : 2,
                                      spacingAfter: 10,
                                      headIndent: quoteIndent + 10),
                range: NSRange(location: 0, length: code.length))
            result.append(code)

        case .blockquote(let blocks):
            for inner in blocks {
                result.append(renderBlock(inner, quoteDepth: quoteDepth + 1))
            }

        case .table(let headers, let alignments, let rows):
            result.append(renderTable(headers: headers, alignments: alignments,
                                      rows: rows, quoteIndent: quoteIndent))

        case .mathBlock(let source):
            let text = NSMutableAttributedString(attributedString: renderMath(
                source: source, display: true,
                style: InlineStyle(size: baseSize,
                                   color: quoteDepth > 0
                                       ? .secondaryLabelColor : .labelColor)))
            text.append(NSAttributedString(string: "\n"))
            text.addAttribute(
                .paragraphStyle,
                value: paragraphStyle(spacingBefore: 10, spacingAfter: 12,
                                      headIndent: quoteIndent,
                                      alignment: .center),
                range: NSRange(location: 0, length: text.length))
            result.append(text)

        case .thematicBreak:
            let line = NSMutableAttributedString(attributedString: styledText(
                String(repeating: "─", count: 48),
                style: InlineStyle(size: baseSize * 0.8,
                                   color: .secondaryLabelColor)))
            line.append(NSAttributedString(string: "\n"))
            line.addAttribute(
                .paragraphStyle,
                value: paragraphStyle(spacingBefore: 6, spacingAfter: 10,
                                      headIndent: quoteIndent,
                                      alignment: .center),
                range: NSRange(location: 0, length: line.length))
            result.append(line)
        }
        return result
    }

    private func renderTable(headers: [[MarkdownInline]],
                             alignments: [MarkdownTableAlignment],
                             rows: [[[MarkdownInline]]],
                             quoteIndent: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let columns = max(headers.count, 1)
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.collapsesBorders = true
        table.hidesEmptyCells = false

        func appendRow(_ cells: [[MarkdownInline]], rowIndex: Int, isHeader: Bool) {
            for column in 0..<columns {
                let cellBlock = NSTextTableBlock(
                    table: table, startingRow: rowIndex, rowSpan: 1,
                    startingColumn: column, columnSpan: 1)
                cellBlock.setBorderColor(
                    NSColor.secondaryLabelColor.withAlphaComponent(0.4))
                for edge in [NSRectEdge.minX, .maxX, .minY, .maxY] {
                    cellBlock.setWidth(0.5, type: .absoluteValueType,
                                       for: .border, edge: edge)
                }
                if isHeader {
                    cellBlock.backgroundColor = NSColor.secondaryLabelColor
                        .withAlphaComponent(0.14)
                }
                let alignment: NSTextAlignment
                switch column < alignments.count ? alignments[column] : .none {
                case .center: alignment = .center
                case .right: alignment = .right
                case .left, .none: alignment = .natural
                }
                let style = paragraphStyle(spacingAfter: 2, alignment: alignment)
                style.textBlocks = [cellBlock]
                let cellText = NSMutableAttributedString(
                    attributedString: renderInlines(
                        column < cells.count ? cells[column] : [],
                        style: InlineStyle(size: baseSize * 0.95,
                                           bold: isHeader)))
                cellText.append(NSAttributedString(string: "\n"))
                cellText.addAttribute(
                    .paragraphStyle, value: style,
                    range: NSRange(location: 0, length: cellText.length))
                result.append(cellText)
            }
        }

        appendRow(headers, rowIndex: 0, isHeader: true)
        for (offset, row) in rows.enumerated() {
            appendRow(row, rowIndex: offset + 1, isHeader: false)
        }
        result.append(NSAttributedString(string: "\n"))
        return result
    }
}
