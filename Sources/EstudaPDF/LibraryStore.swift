import Foundation
import Combine
import PDFKit
import AppKit

/// Guarda a biblioteca, o progresso e a atividade diária.
/// Tudo fica num único JSON em ~/Library/Application Support/EstudaPDF/library.json
final class LibraryStore: ObservableObject {
    @Published private(set) var data: LibraryData
    @Published var lastSaveError: String?

    private var thumbnailCache: [UUID: NSImage] = [:]
    private var failedThumbnails: Set<UUID> = []

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("EstudaPDF", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }

    init() {
        data = LibraryData()
        load()
    }

    // MARK: - Persistência

    private func load() {
        guard let raw = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(LibraryData.self, from: raw) {
            data = decoded
            pruneOldActivity()
        } else {
            // Preserva o arquivo ilegível antes que qualquer save() o sobrescreva.
            try? raw.write(to: fileURL.appendingPathExtension("corrompido"))
            lastSaveError = "Não consegui ler seus dados salvos. Guardei uma cópia em library.json.corrompido e comecei uma biblioteca nova."
        }
    }

    /// Remove atividade com mais de ~400 dias para o JSON não crescer sem limite.
    /// As chaves são "yyyy-MM-dd", então a comparação de texto equivale à de data.
    private func pruneOldActivity() {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -400, to: Date()) else { return }
        let cutoffKey = DayKey.string(for: cutoff)
        let before = data.activity.count
        data.activity = data.activity.filter { $0.key >= cutoffKey }
        if data.activity.count != before {
            save()
        }
    }

    func clearSaveError() {
        lastSaveError = nil
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let raw = try encoder.encode(data)
            try raw.write(to: fileURL, options: .atomic)
        } catch {
            lastSaveError = "Não consegui salvar seu progresso: \(error.localizedDescription)"
        }
    }

    // MARK: - Consultas

    var books: [Book] {
        data.books.sorted {
            ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt)
        }
    }

    func book(id: UUID) -> Book? {
        data.books.first { $0.id == id }
    }

    var todayActivity: DayActivity {
        data.activity[DayKey.today] ?? DayActivity()
    }

    /// Dias seguidos com alguma atividade (páginas ou minutos), contando hoje ou ontem.
    var streak: Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: Date())

        func hasActivity(_ date: Date) -> Bool {
            guard let activity = data.activity[DayKey.string(for: date)] else { return false }
            return activity.pages > 0 || activity.minutes > 0
        }

        if !hasActivity(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  hasActivity(yesterday) else { return 0 }
            day = yesterday
        }

        var count = 0
        while hasActivity(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    var totalStudiedPages: Int {
        data.books.reduce(0) { $0 + $1.studiedPages.count }
    }

    /// Ajusta progresso/marcadores/notas ao total de páginas atual do arquivo
    /// (relink ou reimportação para um PDF mais curto).
    private static func clampToTotalPages(_ book: inout Book) {
        guard book.totalPages > 0 else { return }
        let last = book.totalPages - 1
        book.lastPage = min(max(0, book.lastPage), last)
        book.furthestPage = min(max(0, book.furthestPage), last)
        book.studiedPages = book.studiedPages.filter { $0 >= 0 && $0 <= last }
        book.bookmarks = book.bookmarks.filter { $0.page >= 0 && $0.page <= last }
        book.notes = book.notes.filter { $0.page >= 0 && $0.page <= last }
    }

    // MARK: - Importação

    /// Importa os PDFs e devolve os nomes dos arquivos que falharam.
    @discardableResult
    func importURLs(_ urls: [URL]) -> [String] {
        var failed: [String] = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            guard let document = PDFDocument(url: url), document.pageCount > 0, !document.isLocked else {
                failed.append(url.lastPathComponent)
                continue
            }

            let bookmark = (try? url.bookmarkData(options: [.withSecurityScope],
                                                  includingResourceValuesForKeys: nil,
                                                  relativeTo: nil))
                ?? (try? url.bookmarkData())

            if let index = data.books.firstIndex(where: { $0.path == url.path }) {
                // Já existe: só atualiza o acesso, sem zerar o progresso.
                data.books[index].bookmarkData = bookmark
                data.books[index].totalPages = document.pageCount
                Self.clampToTotalPages(&data.books[index])
                thumbnailCache[data.books[index].id] = nil
                failedThumbnails.remove(data.books[index].id)
                continue
            }

            let attributeTitle = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackTitle = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized

            let book = Book(
                title: (attributeTitle?.isEmpty == false) ? attributeTitle! : fallbackTitle,
                fileName: url.lastPathComponent,
                path: url.path,
                bookmarkData: bookmark,
                totalPages: document.pageCount
            )
            data.books.append(book)
        }
        save()
        return failed
    }

    func removeBook(id: UUID) {
        data.books.removeAll { $0.id == id }
        thumbnailCache[id] = nil
        failedThumbnails.remove(id)
        save()
    }

    /// Atualiza o caminho guardado quando o bookmark resolve para um local novo.
    func updateResolvedPath(id: UUID, url: URL) {
        guard let book = book(id: id), book.path != url.path else { return }
        updateBook(id: id) { $0.path = url.path }
    }

    /// Reaponta um livro para um novo local do arquivo, mantendo todo o progresso.
    func relinkBook(id: UUID, to url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url), document.pageCount > 0, !document.isLocked else { return }
        let bookmark = (try? url.bookmarkData(options: [.withSecurityScope],
                                              includingResourceValuesForKeys: nil,
                                              relativeTo: nil))
            ?? (try? url.bookmarkData())
        updateBook(id: id) { book in
            book.path = url.path
            book.fileName = url.lastPathComponent
            book.bookmarkData = bookmark
            book.totalPages = document.pageCount
            Self.clampToTotalPages(&book)
        }
        thumbnailCache[id] = nil
        failedThumbnails.remove(id)
    }

    /// Resolve o URL atual do arquivo (segue o arquivo se ele for movido/renomeado).
    func resolveURL(for book: Book) -> URL? {
        if let bookmark = book.bookmarkData {
            // Tenta com e sem security scope: a criação pode ter caído no bookmark comum.
            for options: URL.BookmarkResolutionOptions in [[.withSecurityScope], []] {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: bookmark,
                                      options: options,
                                      relativeTo: nil,
                                      bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
        }
        let url = URL(fileURLWithPath: book.path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func thumbnail(for book: Book) -> NSImage? {
        if let cached = thumbnailCache[book.id] { return cached }
        if failedThumbnails.contains(book.id) { return nil }
        guard let url = resolveURL(for: book) else {
            failedThumbnails.insert(book.id)
            return nil
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url),
              let page = document.page(at: 0) else {
            failedThumbnails.insert(book.id)
            return nil
        }
        let image = page.thumbnail(of: NSSize(width: 240, height: 320), for: .cropBox)
        thumbnailCache[book.id] = image
        return image
    }

    // MARK: - Progresso

    private func updateBook(id: UUID, _ mutate: (inout Book) -> Void) {
        guard let index = data.books.firstIndex(where: { $0.id == id }) else { return }
        mutate(&data.books[index])
        save()
    }

    func touchOpened(id: UUID) {
        updateBook(id: id) { $0.lastOpenedAt = Date() }
    }

    /// Salva só a posição de retomada, na hora, sem contar como estudo.
    /// Folhear, pular pelo índice ou saltar para um resultado de busca
    /// atualiza onde o livro reabre, mas não infla meta nem progresso.
    func savePosition(id: UUID, page: Int) {
        guard let book = book(id: id), isValidPage(book, page) else { return }
        guard book.lastPage != page else { return }
        updateBook(id: id) { $0.lastPage = page }
    }

    /// Registra que a página foi de fato estudada (permanência mínima no
    /// leitor): avança a página mais distante e conta na meta do dia,
    /// uma única vez por página por dia.
    func recordStudiedVisit(id: UUID, page: Int) {
        guard let book = book(id: id), isValidPage(book, page) else { return }
        if page > book.furthestPage {
            updateBook(id: id) { $0.furthestPage = page }
        }
        let key = "\(id.uuidString):\(page)"
        var activity = todayActivity
        if !activity.visited.contains(key) {
            activity.visited.append(key)
            activity.pages += 1
            data.activity[DayKey.today] = activity
            save()
        }
    }

    private func isValidPage(_ book: Book, _ page: Int) -> Bool {
        page >= 0 && page < book.totalPages
    }

    func toggleStudied(id: UUID, page: Int) {
        guard let book = book(id: id), isValidPage(book, page) else { return }
        updateBook(id: id) { book in
            if let index = book.studiedPages.firstIndex(of: page) {
                book.studiedPages.remove(at: index)
            } else {
                book.studiedPages.append(page)
                book.studiedPages.sort()
            }
        }
    }

    func markStudiedThrough(id: UUID, page: Int) {
        guard let book = book(id: id), book.totalPages > 0, page >= 0 else { return }
        let last = min(page, book.totalPages - 1)
        updateBook(id: id) { book in
            let pages = Set(book.studiedPages).union(0...last)
            book.studiedPages = pages.sorted()
        }
    }

    func setExercisesDone(id: UUID, count: Int) {
        updateBook(id: id) { $0.exercisesDone = max(0, count) }
    }

    func resetProgress(id: UUID) {
        updateBook(id: id) { book in
            book.lastPage = 0
            book.furthestPage = 0
            book.studiedPages = []
            book.exercisesDone = 0
        }
    }

    // MARK: - Marcadores e notas

    func addBookmark(id: UUID, page: Int) {
        guard let book = book(id: id), isValidPage(book, page) else { return }
        updateBook(id: id) { book in
            guard !book.bookmarks.contains(where: { $0.page == page }) else { return }
            book.bookmarks.append(BookmarkItem(page: page, label: "Página \(page + 1)"))
            book.bookmarks.sort { $0.page < $1.page }
        }
    }

    func deleteBookmark(id: UUID, bookmarkID: UUID) {
        updateBook(id: id) { $0.bookmarks.removeAll { $0.id == bookmarkID } }
    }

    func noteText(id: UUID, page: Int) -> String {
        book(id: id)?.notes.first(where: { $0.page == page })?.text ?? ""
    }

    func setNote(id: UUID, page: Int, text: String) {
        guard let book = book(id: id), isValidPage(book, page) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        updateBook(id: id) { book in
            book.notes.removeAll { $0.page == page }
            if !trimmed.isEmpty {
                book.notes.append(PageNote(page: page, text: text))
                book.notes.sort { $0.page < $1.page }
            }
        }
    }

    // MARK: - Atividade e ajustes

    func addMinutes(_ minutes: Int) {
        guard minutes > 0 else { return }
        var activity = todayActivity
        activity.minutes += minutes
        data.activity[DayKey.today] = activity
        save()
    }

    func updateSettings(_ settings: AppSettings) {
        data.settings = settings
        save()
    }
}
