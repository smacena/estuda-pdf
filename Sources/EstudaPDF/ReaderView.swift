import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

struct ReaderView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var pomodoro: PomodoroModel

    let bookID: UUID
    let initialPage: Int

    @StateObject private var controller = ReaderController()
    @State private var currentPage: Int
    @State private var pageInput: String
    @State private var resolvedURL: URL?
    @State private var isAccessing = false
    @State private var lastReportedPage: Int?
    @State private var noteSaveWork: DispatchWorkItem?
    @State private var dwellWork: DispatchWorkItem?
    @State private var searchText = ""
    @State private var showInspector = true
    // Padrão pré-marcado: a aba do painel fica como foi deixada.
    @AppStorage("readerInspectorTab") private var inspectorTab: InspectorTab = .outline
    @State private var pageInputHint: String?
    /// Valor do campo quando o aviso foi dado: editar o campo esconde o aviso.
    @State private var pageInputHintFor: String?
    @State private var noteDraft = ""
    @State private var showingRelink = false
    @State private var showingResetConfirm = false
    @State private var relinkFailed = false
    @State private var showingFlashcardSheet = false
    @State private var showingNoSelectionWarning = false
    @State private var flashcardBackDraft = ""
    @State private var flashcardPageDraft: Int?
    @State private var reloadToken = 0
    @State private var resolvedBookmarkStale = false

    // Estático para o timer não reiniciar a cada redesenho da tela.
    private static let minuteTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    enum InspectorTab: String, CaseIterable, Identifiable {
        case outline = "Índice"
        case bookmarks = "Marcadores"
        case notes = "Notas"
        case progress = "Progresso"
        var id: String { rawValue }
    }

    init(bookID: UUID, initialPage: Int) {
        self.bookID = bookID
        self.initialPage = initialPage
        _currentPage = State(initialValue: initialPage)
        _pageInput = State(initialValue: "\(initialPage + 1)")
    }

    private var book: Book? { store.book(id: bookID) }

    var body: some View {
        Group {
            if let book, let url = resolvedURL {
                reader(book: book, url: url)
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
            noteDraft = store.noteText(id: bookID, page: currentPage)
        }
        .onDisappear {
            noteSaveWork?.cancel()
            dwellWork?.cancel()
            saveNoteDraft()
            store.savePosition(id: bookID, page: currentPage)
            stopAccessing()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.willTerminateNotification)) { _ in
            // Cmd+Q não garante onDisappear: salva nota e posição agora.
            noteSaveWork?.cancel()
            saveNoteDraft()
            store.savePosition(id: bookID, page: currentPage)
            store.flushSaveAndWait()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            // Voltou para o app: rearma a permanência da página atual.
            if controller.documentLoaded {
                scheduleStudiedVisit(page: currentPage)
            }
        }
        .onReceive(Self.minuteTimer) { _ in
            // Conta o minuto de leitura, sem dobrar com o Pomodoro em foco.
            // Com a exigência de atividade ligada nos Ajustes (padrão), só
            // com entrada recente: PDF aberto com o dono longe do computador
            // não infla a meta. O Pomodoro segue a mesma opção.
            let pomodoroCounting = pomodoro.isRunning && pomodoro.phase == .focus
            let settings = store.data.settings
            if StudyLogic.shouldCreditMinute(
                idleSeconds: UserInputActivity.secondsSinceLastInput(),
                thresholdSeconds: Double(settings.idleThresholdSeconds),
                requireActivity: settings.requireActivityForMinutes,
                appActive: NSApp.isActive,
                pomodoroCounting: pomodoroCounting,
                documentLoaded: resolvedURL != nil && controller.documentLoaded) {
                store.addMinutes(1)
            }
        }
        .onChange(of: noteDraft) { _ in
            // Autosave: a nota não depende de clicar em Salvar nem de fechar a tela.
            noteSaveWork?.cancel()
            let work = DispatchWorkItem { saveNoteDraft() }
            noteSaveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }
        .fileImporter(isPresented: $showingRelink,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                stopAccessing()
                store.relinkBook(id: bookID, to: url) { success in
                    if success {
                        // Mesmo caminho com arquivo corrigido também recarrega.
                        reloadToken += 1
                    } else {
                        relinkFailed = true
                    }
                    openResolvedFile()
                }
            }
        }
        .alert("Não consegui relocalizar o PDF", isPresented: $relinkFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("O arquivo escolhido não pôde ser aberto como PDF (corrompido, vazio ou com senha). Escolha o PDF original do curso.")
        }
        .alert("Nada selecionado", isPresented: $showingNoSelectionWarning) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Selecione um trecho do texto no PDF e clique em \"Criar flashcard\" de novo. Se o PDF for escaneado (imagem sem texto), crie o cartão manualmente na tela de Flashcards.")
        }
        .sheet(isPresented: $showingFlashcardSheet, onDismiss: { controller.clearSelection() }) {
            FlashcardEditorView(
                title: "Novo flashcard",
                books: store.data.books,
                initialFront: "",
                initialBack: flashcardBackDraft,
                initialBookID: bookID,
                initialPage: flashcardPageDraft
            ) { front, back, cardBookID, page in
                store.addFlashcard(bookID: cardBookID, front: front, back: back, page: page)
                controller.clearSelection()
            }
        }
    }

    // MARK: - Leitor

    private func reader(book: Book, url: URL) -> some View {
        HSplitView {
            VStack(spacing: 0) {
                header(book: book)
                Divider()
                ZStack {
                    PDFKitView(url: url, initialPage: initialPage, controller: controller,
                               onPageChange: { page in
                                   handlePageChange(page)
                               },
                               onDocumentLoaded: { pageCount in
                                   // Total real do documento já aberto: sem reler o arquivo.
                                   // Segunda chamada: bookmark já tratado na
                                   // abertura, não recriar de novo.
                                   store.refreshResolvedFile(
                                       id: bookID, url: url,
                                       bookmarkIsStale: false,
                                       knownTotalPages: pageCount)
                               })
                    .id("\(url.path)-\(reloadToken)")

                    if !controller.documentLoaded,
                       controller.loadErrorMessage == nil {
                        // Tela esqueleto na forma da página, com a etapa:
                        // abrir PDF grande não é tela congelada nem rodinha.
                        ReaderSkeletonView(
                            caption: "Abrindo \(book.title) na página \(min(initialPage + 1, max(book.totalPages, 1))) de \(book.totalPages)…")
                    }

                    if let message = controller.loadErrorMessage {
                        loadErrorView(message: message)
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
                    Text("Página \(currentPage + 1) de \(book.totalPages) • \(Int(book.studiedProgress * 100))% estudado")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    store.toggleStudied(id: bookID, page: currentPage)
                } label: {
                    Label(book.isStudied(currentPage) ? "Estudada" : "Marcar estudada",
                          systemImage: book.isStudied(currentPage) ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .tint(book.isStudied(currentPage) ? Theme.orange : nil)
                .keyboardShortcut("d", modifiers: .command)
                .help("Marcar/desmarcar esta página como estudada (⌘D)")

                Button {
                    prepareFlashcard()
                } label: {
                    Label("Criar flashcard", systemImage: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.bordered)
                .help("Cria um flashcard a partir do texto selecionado no PDF")

                Button {
                    store.toggleBookmark(id: bookID, page: currentPage)
                } label: {
                    Image(systemName: book.bookmarks.contains(where: { $0.page == currentPage })
                          ? "bookmark.fill" : "bookmark")
                }
                .keyboardShortcut("b", modifiers: .command)
                .help("Marcar/desmarcar esta página (⌘B)")
                .accessibilityLabel("Marcar ou desmarcar esta página")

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
                    controller.goTo(page: currentPage - 1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(currentPage <= 0)
                .accessibilityLabel("Página anterior")

                TextField("Página", text: $pageInput)
                    .frame(width: 52)
                    .multilineTextAlignment(.center)
                    .onSubmit {
                        // Postel: "p. 12", " 12 " e "12/300" valem; fora
                        // do intervalo vai ao extremo e avisa na hora.
                        switch StudyLogic.parsePageInput(pageInput,
                                                         totalPages: book.totalPages) {
                        case .value(let value):
                            controller.goTo(page: value - 1)
                            pageInput = "\(value)"
                        case .clamped(let value, let requested):
                            controller.goTo(page: value - 1)
                            pageInput = "\(value)"
                            pageInputHint = "Só vai até \(book.totalPages): fui para a página \(value) (você pediu \(requested))."
                            pageInputHintFor = pageInput
                        case .invalid:
                            pageInput = "\(currentPage + 1)"
                            pageInputHint = "Digite o número da página (1 a \(book.totalPages))."
                            pageInputHintFor = pageInput
                        }
                    }

                Text("de \(book.totalPages)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    controller.goTo(page: currentPage + 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(currentPage >= book.totalPages - 1)
                .accessibilityLabel("Próxima página")

                Divider().frame(height: 18)

                Button {
                    controller.zoomOut()
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .keyboardShortcut("-", modifiers: .command)
                .accessibilityLabel("Diminuir zoom")

                Button("Ajustar") {
                    controller.zoomToFit()
                }

                Button {
                    controller.zoomIn()
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .keyboardShortcut("=", modifiers: .command)
                .accessibilityLabel("Aumentar zoom")

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Buscar no PDF", text: $searchText)
                        .frame(minWidth: 80, idealWidth: 140, maxWidth: 160)
                        .accessibilityLabel("Buscar texto no PDF")
                        .onSubmit { controller.search(searchText) }
                        .onChange(of: searchText) { newValue in
                            // Apagar o termo limpa destaques e contagem.
                            if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                                controller.clearSearch()
                            }
                        }

                    if controller.isSearching {
                        // Mostra o trabalho: quantos já achou, não só girar.
                        ProgressView()
                            .controlSize(.small)
                        Text(StudyLogic.searchProgressLabel(
                            found: controller.searchCount))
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
                        .accessibilityLabel("Limpar busca no PDF")
                    }
                }
            }
            .buttonStyle(.borderless)

            if let pageInputHint, pageInput == pageInputHintFor {
                Text(pageInputHint)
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
                outlineList
            case .bookmarks:
                bookmarkList(book: book)
            case .notes:
                notesPanel(book: book)
            case .progress:
                progressPanel(book: book)
            }
        }
    }

    private var outlineList: some View {
        Group {
            let items = controller.outline
            if !controller.documentLoaded && controller.loadErrorMessage == nil {
                OutlineSkeletonView()
            } else if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.bullet")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Este PDF não tem índice interno.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(items) { item in
                    Button {
                        controller.goTo(page: item.page)
                    } label: {
                        HStack {
                            Text(item.title)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            Text("\(item.page + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, CGFloat(min(item.level, 6)) * 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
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
                    Text("Nenhum marcador ainda.\nUse ⌘B para marcar a página atual.")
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
                                controller.goTo(page: bookmark.page)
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
            Text("Nota da página \(currentPage + 1)")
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
                        controller.goTo(page: note.page)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Página \(note.page + 1)")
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
                Text("Até a página \(min(book.furthestPage + 1, max(book.totalPages, 1))) de \(book.totalPages) (\(Int(book.readingProgress * 100))%)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Estudado")
                    .font(.subheadline.weight(.semibold))
                ThinProgressBar(fraction: book.studiedProgress)
                Text("\(book.visibleStudiedCount) páginas marcadas (\(Int(book.studiedProgress * 100))%)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                store.markStudiedThrough(id: bookID, page: currentPage)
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
                    controller.goTo(page: 0)
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Páginas estudadas, exercícios e posição de leitura serão apagados. Marcadores e notas são mantidos.")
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
            Text("Seu progresso, marcadores e notas estão salvos. É só apontar onde o PDF está agora.")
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

    private func handlePageChange(_ page: Int) {
        // Ignora reportes repetidos da mesma página (abertura, busca na página
        // atual): sem isso, abrir o livro contaria página na meta do dia e a
        // nota sendo digitada seria sobrescrita.
        guard page != lastReportedPage else { return }
        lastReportedPage = page
        if page != currentPage {
            saveNoteDraft()
        }
        currentPage = page
        pageInput = "\(page + 1)"
        noteDraft = store.noteText(id: bookID, page: page)
        // Posição de retomada salva na hora; a página só conta na meta e no
        // progresso depois de uma permanência mínima nela. Folhear rápido,
        // pular pelo índice ou saltar para um resultado de busca não conta.
        store.savePosition(id: bookID, page: page)
        scheduleStudiedVisit(page: page)
    }

    private func scheduleStudiedVisit(page: Int) {
        dwellWork?.cancel()
        let work = DispatchWorkItem {
            if currentPage == page && NSApp.isActive {
                store.recordStudiedVisit(id: bookID, page: page)
            }
        }
        dwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func saveNoteDraft() {
        if noteDraft != store.noteText(id: bookID, page: currentPage) {
            store.setNote(id: bookID, page: currentPage, text: noteDraft)
        }
    }

    private func openResolvedFile() {
        stopAccessing()
        guard let book, let resolved = store.resolveURLInfo(for: book) else {
            resolvedURL = nil
            return
        }
        resolvedURL = resolved.url
        resolvedBookmarkStale = resolved.bookmarkIsStale
        isAccessing = resolved.url.startAccessingSecurityScopedResource()
        // Caminho/bookmark agora; o total de páginas chega do documento
        // aberto no leitor (onDocumentLoaded), sem ler o arquivo de novo.
        store.refreshResolvedFile(id: bookID, url: resolved.url,
                                  bookmarkIsStale: resolved.bookmarkIsStale)
    }

    private func prepareFlashcard() {
        controller.captureSelection()
        guard controller.hasFreshSelection else {
            controller.clearSelection()
            showingNoSelectionWarning = true
            return
        }
        let text = controller.selectedText
        guard !text.isEmpty else {
            showingNoSelectionWarning = true
            return
        }
        let page = controller.selectedPage ?? currentPage
        flashcardPageDraft = page
        if let book {
            flashcardBackDraft = text + "\n\n— \(book.title), página \(page + 1)"
        } else {
            flashcardBackDraft = text
        }
        showingFlashcardSheet = true
    }

    private func stopAccessing() {
        if isAccessing, let url = resolvedURL {
            url.stopAccessingSecurityScopedResource()
        }
        isAccessing = false
    }
}
