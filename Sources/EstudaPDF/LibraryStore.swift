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
    private var saveWork: DispatchWorkItem?
    private var terminateObserver: NSObjectProtocol?
    private var dayChangeObserver: NSObjectProtocol?

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("EstudaPDF", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }

    init() {
        data = LibraryData()
        load()
        // Save é coalescido (ver save()); no encerramento, grava na hora.
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushSave()
        }
        // Virada de meia-noite com o app aberto e ocioso: meta, sequência e
        // vencidos são computados a partir de "hoje" e precisam redesenhar.
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.pruneOldActivity()
            self.objectWillChange.send()
        }
    }

    // MARK: - Persistência

    private func load() {
        // Arquivo inexistente = primeira execução. Existente mas ilegível
        // (permissão/disco) NÃO pode virar biblioteca vazia que o primeiro
        // save sobrescreve: preserva cópia e avisa, como no decode falho.
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        guard let raw = try? Data(contentsOf: fileURL) else {
            preserveUnreadableFile()
            lastSaveError = "Não consegui ler seus dados salvos. Guardei uma cópia de segurança e comecei uma biblioteca nova."
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(LibraryData.self, from: raw) {
            data = StudyLogic.sanitized(decoded)
            pruneOldActivity()
        } else {
            // Preserva o arquivo ilegível antes que qualquer save() o sobrescreva,
            // sem apagar um backup anterior.
            var backup = fileURL.appendingPathExtension("corrompido")
            if FileManager.default.fileExists(atPath: backup.path) {
                let stamp = Int(Date().timeIntervalSince1970)
                backup = fileURL.appendingPathExtension("corrompido-\(stamp)")
            }
            try? raw.write(to: backup)
            lastSaveError = "Não consegui ler seus dados salvos. Guardei uma cópia em \(backup.lastPathComponent) e comecei uma biblioteca nova."
        }
    }

    private func preserveUnreadableFile() {
        var backup = fileURL.appendingPathExtension("corrompido")
        if FileManager.default.fileExists(atPath: backup.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            backup = fileURL.appendingPathExtension("corrompido-\(stamp)")
        }
        try? FileManager.default.copyItem(at: fileURL, to: backup)
    }

    /// Remove atividade com mais de ~400 dias para o JSON não crescer sem limite.
    /// As chaves são "yyyy-MM-dd", então a comparação de texto equivale à de data.
    private func pruneOldActivity() {
        let pruned = StudyLogic.prunedActivity(data.activity, today: Date())
        if pruned.count != data.activity.count {
            data.activity = pruned
            flushSave()
        }
    }

    func clearSaveError() {
        lastSaveError = nil
    }

    /// Agenda a gravação coalescendo mudanças rápidas (virar várias páginas
    /// não reescreve o JSON inteiro a cada página). `flushSave` grava já.
    private func save() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.writeToDisk() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func flushSave() {
        saveWork?.cancel()
        saveWork = nil
        writeToDisk()
    }

    private func writeToDisk() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let raw = try encoder.encode(data)
            // Backup rotativo do estado anterior: corrupção parcial, downgrade
            // ou bug lógico não destroem a única cópia boa.
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let backup = fileURL.appendingPathExtension("bak")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: fileURL, to: backup)
            }
            try raw.write(to: fileURL, options: .atomic)
            // Notas e cartões são texto pessoal: só o dono lê.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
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

    /// Dias seguidos com alguma atividade (páginas, minutos ou revisões),
    /// contando hoje ou ontem. A regra vive em StudyLogic e é testada no Linux.
    var streak: Int {
        StudyLogic.streak(activity: data.activity, today: Date())
    }

    var totalStudiedPages: Int {
        data.books.reduce(0) { $0 + $1.studiedPages.count }
    }

    /// Ajusta progresso/marcadores/notas ao total de páginas atual do arquivo
    /// (relink ou reimportação para um PDF mais curto).
    private static func clampToTotalPages(_ book: inout Book) {
        StudyLogic.clampBook(&book)
    }

    // MARK: - Importação

    /// Importa os PDFs e devolve os nomes dos arquivos que falharam.
    @discardableResult
    func importURLs(_ urls: [URL]) -> [String] {
        var failed: [String] = []
        // Caminhos canônicos pré-calculados: importar N arquivos não resolve
        // symlinks da biblioteca inteira N vezes.
        var canonicalPaths = data.books.map {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path
        }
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

            let canonical = url.resolvingSymlinksInPath().path
            if let index = canonicalPaths.firstIndex(of: canonical) {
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
            canonicalPaths.append(canonical)
        }
        save()
        return failed
    }

    func removeBook(id: UUID) {
        data.books.removeAll { $0.id == id }
        // Cartões do livro removido ficam sem origem, não órfãos.
        for index in data.flashcards.indices where data.flashcards[index].bookID == id {
            data.flashcards[index].bookID = nil
            data.flashcards[index].page = nil
        }
        thumbnailCache[id] = nil
        failedThumbnails.remove(id)
        save()
    }

    /// Reaponta um livro para um novo local do arquivo, mantendo todo o progresso.
    @discardableResult
    func relinkBook(id: UUID, to url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url), document.pageCount > 0, !document.isLocked else {
            return false
        }
        // Relink para o arquivo de outro livro criaria dois progressos para
        // o mesmo PDF; recusa (a tela mostra o alerta de falha).
        let canonical = url.resolvingSymlinksInPath().path
        let duplicatesOther = data.books.contains {
            $0.id != id
                && URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == canonical
        }
        guard !duplicatesOther else { return false }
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
        return true
    }

    /// Resolve o URL atual do arquivo (segue o arquivo se ele for movido/renomeado).
    func resolveURL(for book: Book) -> URL? {
        resolveURLInfo(for: book)?.url
    }

    /// Como `resolveURL`, mas avisa se o bookmark está vencido (stale) e
    /// precisa ser recriado antes que pare de resolver.
    func resolveURLInfo(for book: Book) -> (url: URL, bookmarkIsStale: Bool)? {
        if let bookmark = book.bookmarkData {
            // Tenta com e sem security scope: a criação pode ter caído no bookmark comum.
            let optionSets: [URL.BookmarkResolutionOptions] = [[.withSecurityScope], []]
            for options in optionSets {
                var stale = false
                if let url = try? URL(resolvingBookmarkData: bookmark,
                                      options: options,
                                      relativeTo: nil,
                                      bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: url.path) {
                    return (url, stale)
                }
            }
        }
        let url = URL(fileURLWithPath: book.path)
        return FileManager.default.fileExists(atPath: url.path) ? (url, false) : nil
    }

    /// Atualiza caminho e, se o bookmark estava vencido, recria o bookmark.
    func refreshResolvedFile(id: UUID, url: URL, bookmarkIsStale: Bool) {
        guard let book = book(id: id) else { return }
        var newBookmark: Data?
        if bookmarkIsStale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            newBookmark = (try? url.bookmarkData(options: [.withSecurityScope],
                                                 includingResourceValuesForKeys: nil,
                                                 relativeTo: nil))
                ?? (try? url.bookmarkData())
        }
        // Relê o total de páginas do arquivo real: corrige total zerado ou de
        // uma versão antiga do PDF substituído no disco.
        let accessing = url.startAccessingSecurityScopedResource()
        let realTotal = PDFDocument(url: url)?.pageCount ?? 0
        if accessing { url.stopAccessingSecurityScopedResource() }
        let totalChanged = realTotal > 0 && realTotal != book.totalPages
        guard book.path != url.path || newBookmark != nil || totalChanged else { return }
        updateBook(id: id) { book in
            book.path = url.path
            if let newBookmark {
                book.bookmarkData = newBookmark
            }
            if totalChanged {
                book.totalPages = realTotal
                Self.clampToTotalPages(&book)
            }
        }
    }

    func cachedThumbnail(id: UUID) -> NSImage? {
        thumbnailCache[id]
    }

    func thumbnailFailed(id: UUID) -> Bool {
        failedThumbnails.contains(id)
    }

    func storeThumbnail(_ image: NSImage?, id: UUID) {
        if let image {
            thumbnailCache[id] = image
            failedThumbnails.remove(id)
        } else {
            failedThumbnails.insert(id)
        }
    }

    /// Gera a capa sem tocar no estado do store (pode rodar fora da main thread).
    static func makeThumbnail(url: URL) -> NSImage? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url),
              let page = document.page(at: 0) else { return nil }
        return page.thumbnail(of: NSSize(width: 240, height: 320), for: .cropBox)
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
        StudyLogic.isValidPage(totalPages: book.totalPages, page: page)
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
        data.settings = StudyLogic.sanitizedSettings(settings)
        flushSave()
    }

    // MARK: - Flashcards

    var flashcards: [Flashcard] {
        data.flashcards.sorted { $0.createdAt > $1.createdAt }
    }

    var dueFlashcards: [Flashcard] {
        SpacedRepetition.dueCards(data.flashcards)
    }

    var dueFlashcardCount: Int {
        // Sem ordenar: isto é lido a cada render da barra lateral.
        data.flashcards.reduce(0) { $0 + (SpacedRepetition.isDue($1) ? 1 : 0) }
    }

    func flashcard(id: UUID) -> Flashcard? {
        data.flashcards.first { $0.id == id }
    }

    @discardableResult
    func addFlashcard(bookID: UUID?, front: String, back: String, page: Int?) -> Flashcard? {
        let cleanFront = front.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBack = back.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanFront.isEmpty, !cleanBack.isEmpty else { return nil }
        let card = Flashcard(bookID: bookID, front: cleanFront, back: cleanBack, page: page)
        data.flashcards.append(card)
        flushSave()
        return card
    }

    func updateFlashcard(id: UUID, front: String, back: String, bookID: UUID?, page: Int?) {
        let cleanFront = front.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBack = back.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanFront.isEmpty, !cleanBack.isEmpty,
              let index = data.flashcards.firstIndex(where: { $0.id == id }) else { return }
        data.flashcards[index].front = cleanFront
        data.flashcards[index].back = cleanBack
        data.flashcards[index].bookID = bookID
        data.flashcards[index].page = page
        flushSave()
    }

    func deleteFlashcard(id: UUID) {
        data.flashcards.removeAll { $0.id == id }
        flushSave()
    }

    /// Aplica a nota da revisão, reagenda o cartão e conta a revisão no dia
    /// (entra para a sequência de estudo). Devolve o cartão atualizado.
    @discardableResult
    func reviewFlashcard(id: UUID, grade: ReviewGrade, now: Date = Date()) -> Flashcard? {
        guard let index = data.flashcards.firstIndex(where: { $0.id == id }) else { return nil }
        let updated = SpacedRepetition.schedule(card: data.flashcards[index], grade: grade, now: now)
        data.flashcards[index] = updated
        var activity = todayActivity
        activity.reviews += 1
        data.activity[DayKey.today] = activity
        flushSave()
        return updated
    }
}
