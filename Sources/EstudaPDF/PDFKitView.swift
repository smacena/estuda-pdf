import SwiftUI
import PDFKit
import AppKit

struct OutlineItem: Identifiable {
    let id: String
    let title: String
    let page: Int
    let level: Int
}

/// Ponte entre os controles SwiftUI e o PDFView do PDFKit.
final class ReaderController: NSObject, ObservableObject, PDFDocumentDelegate {
    weak var pdfView: PDFView?
    var document: PDFDocument?

    @Published var documentLoaded = false
    /// Mensagem quando o arquivo existe mas não abre (corrompido, vazio ou com senha).
    @Published var loadErrorMessage: String?
    /// Índice calculado uma única vez ao carregar o documento.
    @Published private(set) var outline: [OutlineItem] = []

    @Published var searchCount = 0
    @Published var searchIndex = 0
    @Published var isSearching = false
    /// True quando a busca parou no teto de resultados.
    @Published var searchTruncated = false
    /// True depois de uma busca concluída (distingue "não achou" de "não buscou").
    @Published var hasSearched = false

    /// Último texto selecionado no PDF (normalizado) e a página dele.
    /// Guardado porque clicar num botão SwiftUI pode limpar a seleção viva.
    @Published private(set) var selectedText = ""
    @Published private(set) var selectedPage: Int?
    private(set) var selectedAt: Date?

    private var searchSelections: [PDFSelection] = []
    /// Buscas são serializadas: o delegate do PDFKit não carrega token, então
    /// uma busca nova só começa depois do fim da anterior. Sem isso, o fim da
    /// busca antiga descartava os resultados da nova.
    private var searchActive = false
    private var searchCancelling = false
    private var pendingQuery: String?
    /// Teto de resultados: termo comum em PDF grande geraria milhares de
    /// destaques e travaria a rolagem; 500 é mais do que suficiente para navegar.
    private let searchResultLimit = 500

    // MARK: - Carregamento

    func beginLoading() {
        // Cancela a busca ANTES de zerar o documento, senão o cancel cai no
        // nil e searchActive nunca volta a false (busca morta na sessão).
        resetSearchState()
        clearSelection()
        documentLoaded = false
        loadErrorMessage = nil
        outline = []
        document = nil
    }

    func failLoading(_ message: String) {
        resetSearchState()
        document = nil
        outline = []
        documentLoaded = false
        loadErrorMessage = message
    }

    private func resetSearchState() {
        pendingQuery = nil
        document?.cancelFindString()
        searchActive = false
        searchCancelling = false
        searchSelections = []
        searchCount = 0
        searchIndex = 0
        isSearching = false
        searchTruncated = false
        hasSearched = false
        pdfView?.highlightedSelections = nil
    }

    func finishLoading(document: PDFDocument, view: PDFView) {
        self.document = document
        pdfView = view
        outline = Self.makeOutline(document: document)
        loadErrorMessage = nil
        documentLoaded = true
    }

    private static func makeOutline(document: PDFDocument) -> [OutlineItem] {
        guard let root = document.outlineRoot else { return [] }
        var items: [OutlineItem] = []
        var counter = 0

        func walk(_ outline: PDFOutline, level: Int) {
            // Teto de profundidade: PDF malformado com índice cíclico ou
            // absurdamente aninhado não pode travar o app em recursão infinita.
            guard level < 32 else { return }
            for i in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: i) else { continue }
                if let page = child.destination?.page {
                    let pageIndex = document.index(for: page)
                    if pageIndex != NSNotFound, pageIndex < document.pageCount {
                        counter += 1
                        items.append(OutlineItem(
                            id: "\(counter)-\(pageIndex)",
                            title: child.label ?? "Sem título",
                            page: pageIndex,
                            level: level
                        ))
                    }
                }
                walk(child, level: level + 1)
            }
        }

        walk(root, level: 0)
        return items
    }

    // MARK: - Navegação e zoom

    func goTo(page: Int) {
        guard let document, page >= 0, page < document.pageCount,
              let pdfPage = document.page(at: page) else { return }
        pdfView?.go(to: pdfPage)
    }

    func zoomIn() {
        pdfView?.autoScales = false
        pdfView?.zoomIn(nil)
    }

    func zoomOut() {
        pdfView?.autoScales = false
        pdfView?.zoomOut(nil)
    }

    func zoomToFit() {
        pdfView?.autoScales = true
    }

    // MARK: - Seleção de texto (flashcards)

    /// Lê a seleção viva do PDFView. Só atualiza se houver texto de verdade:
    /// limpar a seleção clicando num botão não apaga o último trecho capturado.
    func captureSelection() {
        guard let selection = pdfView?.currentSelection,
              let raw = selection.string else { return }
        let text = StudyLogic.normalizeSelectedText(raw)
        guard !text.isEmpty else { return }
        selectedText = text
        selectedAt = Date()
        if let document, let firstPage = selection.pages.first {
            let index = document.index(for: firstPage)
            selectedPage = (index != NSNotFound && index < document.pageCount) ? index : nil
        } else {
            selectedPage = nil
        }
    }

    func clearSelection() {
        selectedText = ""
        selectedPage = nil
        selectedAt = nil
        pdfView?.currentSelection = nil
    }

    /// Seleção capturada há mais de 30s não vale mais: evita ressuscitar um
    /// trecho antigo quando o usuário clica sem nada selecionado. O clique no
    /// botão acontece segundos depois de selecionar, então 30s sobra.
    var hasFreshSelection: Bool {
        guard !selectedText.isEmpty, let selectedAt else { return false }
        return Date().timeIntervalSince(selectedAt) <= 30
    }

    // MARK: - Busca assíncrona
    // beginFindString roda fora da thread principal e avisa cada resultado
    // pelo delegate; a busca síncrona (findString) congelava a interface em
    // PDF grande com termo comum.

    func search(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, document != nil else {
            clearSearch()
            return
        }
        if searchActive {
            // Espera o fim da busca atual; o delegate inicia esta em seguida.
            pendingQuery = trimmed
            searchCancelling = true
            document?.cancelFindString()
            return
        }
        startSearch(trimmed)
    }

    private func startSearch(_ query: String) {
        guard let document else { return }
        searchSelections = []
        searchCount = 0
        searchIndex = 0
        searchTruncated = false
        hasSearched = false
        searchCancelling = false
        searchActive = true
        document.delegate = self
        isSearching = true
        document.beginFindString(query, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    func didMatchString(_ instance: PDFSelection) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.searchActive, !self.searchCancelling else { return }
            // Resultado tardio de um documento anterior não entra nesta busca.
            if let matchDocument = instance.pages.first?.document,
               matchDocument !== self.document {
                return
            }
            guard self.searchSelections.count < self.searchResultLimit else {
                self.searchTruncated = true
                self.searchCancelling = true
                self.document?.cancelFindString()
                self.finishSearchUI()
                return
            }
            self.searchSelections.append(instance)
            self.searchCount = self.searchSelections.count
            self.pdfView?.highlightedSelections = self.searchSelections
            if self.searchSelections.count == 1 {
                self.searchIndex = 0
                self.pdfView?.go(to: instance)
            }
        }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        let endedDocument = notification.object as? PDFDocument
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let endedDocument, endedDocument !== self.document {
                return
            }
            self.searchActive = false
            self.searchCancelling = false
            if let pending = self.pendingQuery {
                self.pendingQuery = nil
                self.startSearch(pending)
            } else {
                self.finishSearchUI()
            }
        }
    }

    private func finishSearchUI() {
        isSearching = false
        hasSearched = true
        searchCount = searchSelections.count
        if searchIndex >= searchSelections.count {
            searchIndex = 0
        }
        pdfView?.highlightedSelections = searchSelections.isEmpty ? nil : searchSelections
    }

    func nextSearchResult() {
        guard !searchSelections.isEmpty else { return }
        searchIndex = (searchIndex + 1) % searchSelections.count
        pdfView?.go(to: searchSelections[searchIndex])
    }

    func previousSearchResult() {
        guard !searchSelections.isEmpty else { return }
        searchIndex = (searchIndex - 1 + searchSelections.count) % searchSelections.count
        pdfView?.go(to: searchSelections[searchIndex])
    }

    func clearSearch() {
        pendingQuery = nil
        if searchActive, document != nil {
            searchCancelling = true
            document?.cancelFindString()
        } else {
            searchActive = false
            searchCancelling = false
        }
        searchSelections = []
        searchCount = 0
        searchIndex = 0
        isSearching = false
        searchTruncated = false
        hasSearched = false
        pdfView?.highlightedSelections = nil
    }
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    let initialPage: Int
    let controller: ReaderController
    let onPageChange: (Int) -> Void
    /// Avisa o total de páginas do documento já aberto, para o store não
    /// precisar reler o arquivo só para conferir o total.
    let onDocumentLoaded: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChange: onPageChange, controller: controller)
    }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.pageShadowsEnabled = true
        view.backgroundColor = NSColor.windowBackgroundColor
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 5.0

        controller.pdfView = view
        // Mutar @Published durante a atualização de view gera warning de
        // runtime; adia para o próximo ciclo da main queue (a ordem FIFO
        // preserva begin -> finish/fail).
        DispatchQueue.main.async { [controller] in
            controller.beginLoading()
        }

        // Abrir o documento fora da thread principal: clicar no livro
        // troca de tela na hora e mostra o esqueleto da página enquanto o
        // PDF grande abre, em vez de congelar a janela no clique. O
        // documento nasce na tarefa e só é tocado na main depois da
        // entrega (nunca das duas ao mesmo tempo).
        let coordinator = context.coordinator
        let targetURL = url
        let targetPage = initialPage
        let loaded = onDocumentLoaded
        let pageChanged = onPageChange
        coordinator.loadTask = Task.detached(priority: .userInitiated) {
            let document = PDFDocument(url: targetURL)
            await MainActor.run {
                // Tela trocou/fechou enquanto abria: descarta o resultado.
                guard !coordinator.isDismantled else { return }
                guard let document else {
                    controller.failLoading("Não consegui abrir este PDF. O arquivo pode estar corrompido.")
                    return
                }
                if document.isLocked {
                    controller.failLoading("Este PDF está protegido por senha e não pode ser aberto aqui.")
                    return
                }
                if document.pageCount == 0 {
                    controller.failLoading("Este PDF está vazio (nenhuma página).")
                    return
                }
                view.document = document
                coordinator.observe(view)
                let page = min(max(targetPage, 0), document.pageCount - 1)
                controller.finishLoading(document: document, view: view)
                loaded(document.pageCount)
                controller.goTo(page: page)
                pageChanged(page)
            }
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        controller.pdfView = nsView
        context.coordinator.onPageChange = onPageChange
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.loadTask?.cancel()
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject {
        var onPageChange: (Int) -> Void
        var loadTask: Task<Void, Never>?
        var isDismantled = false
        private weak var controller: ReaderController?
        private var observers: [NSObjectProtocol] = []

        init(onPageChange: @escaping (Int) -> Void, controller: ReaderController) {
            self.onPageChange = onPageChange
            self.controller = controller
        }

        func observe(_ pdfView: PDFView) {
            let pageObserver = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                guard let self, let pdfView,
                      let document = pdfView.document,
                      let page = pdfView.currentPage else { return }
                let index = document.index(for: page)
                guard index != NSNotFound, index < document.pageCount else { return }
                self.onPageChange(index)
            }
            let selectionObserver = NotificationCenter.default.addObserver(
                forName: .PDFViewSelectionChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                self?.controller?.captureSelection()
            }
            observers = [pageObserver, selectionObserver]
        }

        func stopObserving() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
        }
    }
}
