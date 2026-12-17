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

    private var searchSelections: [PDFSelection] = []
    private var searchGeneration = 0
    /// Teto de resultados: termo comum em PDF grande geraria milhares de
    /// destaques e travaria a rolagem; 500 é mais do que suficiente para navegar.
    private let searchResultLimit = 500

    // MARK: - Carregamento

    func beginLoading() {
        documentLoaded = false
        loadErrorMessage = nil
        outline = []
        document = nil
        clearSearch()
    }

    func failLoading(_ message: String) {
        document = nil
        outline = []
        documentLoaded = false
        loadErrorMessage = message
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

    // MARK: - Busca assíncrona
    // beginFindString roda fora da thread principal e avisa cada resultado
    // pelo delegate; a busca síncrona (findString) congelava a interface em
    // PDF grande com termo comum.

    func search(_ query: String) {
        clearSearch()
        searchGeneration += 1
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let document else { return }
        document.delegate = self
        isSearching = true
        document.beginFindString(trimmed, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    func didMatchString(_ instance: PDFSelection) {
        let generation = searchGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isSearching, generation == self.searchGeneration else { return }
            guard self.searchSelections.count < self.searchResultLimit else {
                self.searchTruncated = true
                self.document?.cancelFindString()
                self.finishSearch()
                return
            }
            self.searchSelections.append(instance)
            self.searchCount = self.searchSelections.count
            if self.searchSelections.count == 1 {
                self.searchIndex = 0
                self.pdfView?.highlightedSelections = self.searchSelections
                self.pdfView?.go(to: instance)
            }
        }
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.finishSearch()
        }
    }

    private func finishSearch() {
        guard isSearching else { return }
        isSearching = false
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
        searchGeneration += 1
        document?.cancelFindString()
        searchSelections = []
        searchCount = 0
        searchIndex = 0
        isSearching = false
        searchTruncated = false
        pdfView?.highlightedSelections = nil
    }
}

struct PDFKitView: NSViewRepresentable {
    let url: URL
    let initialPage: Int
    let controller: ReaderController
    let onPageChange: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChange: onPageChange)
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

        controller.beginLoading()
        controller.pdfView = view

        guard let document = PDFDocument(url: url) else {
            controller.failLoading("Não consegui abrir este PDF. O arquivo pode estar corrompido.")
            return view
        }
        if document.isLocked {
            controller.failLoading("Este PDF está protegido por senha e não pode ser aberto aqui.")
            return view
        }
        if document.pageCount == 0 {
            controller.failLoading("Este PDF está vazio (nenhuma página).")
            return view
        }

        view.document = document
        context.coordinator.observe(view)
        let page = min(max(initialPage, 0), document.pageCount - 1)
        DispatchQueue.main.async {
            controller.finishLoading(document: document, view: view)
            controller.goTo(page: page)
            onPageChange(page)
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        controller.pdfView = nsView
        context.coordinator.onPageChange = onPageChange
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject {
        var onPageChange: (Int) -> Void
        private var observer: NSObjectProtocol?

        init(onPageChange: @escaping (Int) -> Void) {
            self.onPageChange = onPageChange
        }

        func observe(_ pdfView: PDFView) {
            observer = NotificationCenter.default.addObserver(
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
        }

        func stopObserving() {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            observer = nil
        }
    }
}
