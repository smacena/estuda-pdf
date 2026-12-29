import Foundation
import Combine
import PDFKit
import AppKit
import OSLog

/// Guarda a biblioteca, o progresso e a atividade diária.
/// Tudo fica num único JSON em ~/Library/Application Support/EstudaPDF/library.json
final class LibraryStore: ObservableObject {
    @Published private(set) var data: LibraryData
    @Published var lastSaveError: String?
    /// True enquanto arquivos importados são lidos fora da thread principal.
    @Published private(set) var isImporting = false
    /// Etapa atual da importação (arquivo N de M e nome), para a tela
    /// mostrar o trabalho e quanto falta em vez de uma rodinha genérica.
    @Published private(set) var importProgress: ImportProgress?
    /// Importações simultâneas (arrastar arquivos durante outra importação)
    /// não apagam o indicador uma da outra ao terminar.
    private var activeImports = 0

    struct ImportProgress: Equatable {
        /// Arquivo sendo lido agora (base 1); igual a `total` na organização.
        var current: Int
        var total: Int
        var fileName: String
        /// True na etapa final, aplicando o lote na biblioteca.
        var organizing: Bool

        var fraction: Double {
            // Na organização todos os arquivos já foram lidos.
            StudyLogic.importProgressFraction(
                completed: organizing ? total : current - 1, total: total)
        }

        var label: String {
            organizing
                ? "Organizando a biblioteca…"
                : StudyLogic.importProgressLabel(current: current, total: total,
                                                 fileName: fileName)
        }
    }

    /// Falhas antes engolidas por `try?` (bookmark, backup, permissões)
    /// vão para o log do sistema, para dar para diagnosticar depois.
    private static let logger = Logger(subsystem: "com.sandro.estudapdf",
                                       category: "LibraryStore")

    private var thumbnailCache: [UUID: NSImage] = [:]
    private var failedThumbnails: Set<UUID> = []
    private var saveWork: DispatchWorkItem?
    /// Fila serial de gravação: codificar e escrever o JSON fora da thread
    /// principal, para marcar página/nota/cartão refletir na tela na hora
    /// (interface otimista) sem a escrita bloquear o clique. Serial para
    /// duas gravações nunca se atropelarem fora de ordem.
    private let saveQueue = DispatchQueue(label: "com.sandro.estudapdf.save",
                                          qos: .utility)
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
            // Encerramento é a única hora de esperar a gravação terminar.
            self?.flushSaveAndWait()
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
            if StudyLogic.silentLossDetected(rawData: raw, decoded: decoded) {
                // O decoder tolerante descartou algo (campo com tipo errado):
                // preserva o original antes de qualquer save e avisa, em vez
                // de sobrescrever em silêncio. O que decodificou é aproveitado.
                let backup = preserveCorruptCopy(raw: raw)
                lastSaveError = "Parte dos seus dados salvos estava ilegível e pode ter sido descartada. Guardei o arquivo original em \(backup.lastPathComponent)."
            }
            data = StudyLogic.sanitized(decoded)
            pruneOldActivity()
        } else {
            let backup = preserveCorruptCopy(raw: raw)
            lastSaveError = "Não consegui ler seus dados salvos. Guardei uma cópia em \(backup.lastPathComponent) e comecei uma biblioteca nova."
        }
    }

    /// Guarda cópia `.corrompido` (sem apagar uma anterior), com a mesma
    /// permissão 0600 do library.json: contém notas pessoais.
    @discardableResult
    private func preserveCorruptCopy(raw: Data?) -> URL {
        var backup = fileURL.appendingPathExtension("corrompido")
        if FileManager.default.fileExists(atPath: backup.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            backup = fileURL.appendingPathExtension("corrompido-\(stamp)")
        }
        do {
            if let raw {
                try raw.write(to: backup)
            } else {
                try FileManager.default.copyItem(at: fileURL, to: backup)
            }
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: backup.path)
        } catch {
            Self.logger.error("Falha ao preservar cópia corrompida: \(error.localizedDescription, privacy: .public)")
        }
        return backup
    }

    private func preserveUnreadableFile() {
        preserveCorruptCopy(raw: nil)
    }

    /// Remove atividade além da retenção e esvazia o `visited` de dias
    /// passados (ver StudyLogic.prunedActivity).
    private func pruneOldActivity() {
        let pruned = StudyLogic.prunedActivity(data.activity, today: Date())
        if pruned != data.activity {
            data.activity = pruned
            flushSave()
        }
    }

    func clearSaveError() {
        lastSaveError = nil
    }

    /// Agenda a gravação coalescendo mudanças rápidas (virar várias páginas
    /// não reescreve o JSON inteiro a cada página). A escrita em si roda na
    /// fila de gravação, fora da thread principal: a tela já refletiu a
    /// mudança e nenhum clique espera o disco.
    private func save() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.enqueueWrite() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Grava já (sem esperar os 0,5 s do coalescimento), mas ainda fora da
    /// thread principal. Para o encerramento do app, `flushSaveAndWait`.
    func flushSave() {
        saveWork?.cancel()
        saveWork = nil
        enqueueWrite()
    }

    /// Grava e espera terminar. Só no encerramento: sair do app não pode
    /// perder a última nota/cartão que ainda estava na fila.
    func flushSaveAndWait() {
        saveWork?.cancel()
        saveWork = nil
        let snapshot = data
        saveQueue.sync { [weak self] in
            self?.writeToDisk(snapshot)
        }
    }

    private func enqueueWrite() {
        // `data` é valor: a foto tirada aqui é o que será gravado, mesmo se
        // a tela mudar de novo enquanto a fila trabalha. A fila serial
        // garante que a foto mais nova nunca é sobrescrita pela anterior.
        let snapshot = data
        saveQueue.async { [weak self] in
            self?.writeToDisk(snapshot)
        }
    }

    /// Roda na fila de gravação. Erro de escrita volta para a thread
    /// principal, que é onde o aviso é publicado.
    private func writeToDisk(_ snapshot: LibraryData) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let raw = try encoder.encode(snapshot)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                // Backup rotativo do estado anterior: corrupção parcial,
                // downgrade ou bug lógico não destroem a única cópia boa.
                let backup = fileURL.appendingPathExtension("bak")
                do {
                    try? FileManager.default.removeItem(at: backup)
                    try FileManager.default.copyItem(at: fileURL, to: backup)
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o600], ofItemAtPath: backup.path)
                } catch {
                    Self.logger.error("Falha no backup .bak: \(error.localizedDescription, privacy: .public)")
                }
                saveDailySnapshotIfNeeded()
            }
            try raw.write(to: fileURL, options: .atomic)
            // Notas e cartões são texto pessoal: só o dono lê.
            do {
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            } catch {
                Self.logger.error("Falha ao restringir permissão do library.json: \(error.localizedDescription, privacy: .public)")
            }
        } catch {
            let message = "Não consegui salvar seu progresso: \(error.localizedDescription)"
            DispatchQueue.main.async { [weak self] in
                self?.lastSaveError = message
            }
        }
    }

    /// Snapshot diário: na primeira gravação do dia, o arquivo anterior (o
    /// estado de ontem) vira `library-AAAA-MM-DD.json`. Mantém os 14 mais
    /// recentes — duas gravações ruins seguidas não apagam toda cópia boa.
    private func saveDailySnapshotIfNeeded() {
        let dir = fileURL.deletingLastPathComponent()
        let snapshot = dir.appendingPathComponent(
            StudyLogic.snapshotFileName(dayKey: DayKey.today))
        guard !FileManager.default.fileExists(atPath: snapshot.path) else { return }
        do {
            try FileManager.default.copyItem(at: fileURL, to: snapshot)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: snapshot.path)
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            for name in StudyLogic.snapshotFilesToDelete(fileNames: names) {
                try? FileManager.default.removeItem(
                    at: dir.appendingPathComponent(name))
            }
        } catch {
            Self.logger.error("Falha no snapshot diário: \(error.localizedDescription, privacy: .public)")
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
        data.books.reduce(0) { $0 + $1.visibleStudiedCount }
    }

    /// Saneia o livro ao total de páginas atual do arquivo (relink ou
    /// reimportação). Itens além de um total menor são preservados (A2).
    private static func clampToTotalPages(_ book: inout Book) {
        StudyLogic.clampBook(&book)
    }

    // MARK: - Importação

    /// O que a leitura de um arquivo fora da thread principal devolve: só
    /// valores, nenhum PDFDocument atravessa de thread. Para Markdown,
    /// `pageCount` é o total de seções.
    private struct ImportedFileInfo {
        var url: URL
        var canonicalPath: String
        var pageCount: Int
        var title: String
        var bookmark: Data?
        var kind: BookKind
    }

    /// Teto de leitura de um Markdown: texto de estudo não chega perto
    /// disso; acima, é arquivo errado ou patológico e a importação recusa
    /// em vez de travar o app parseando centenas de MB.
    private static let maximumMarkdownBytes = 32 * 1024 * 1024

    private static func makeBookmark(url: URL) -> Data? {
        do {
            return try url.bookmarkData(options: [.withSecurityScope],
                                        includingResourceValuesForKeys: nil,
                                        relativeTo: nil)
        } catch {
            logger.error("Bookmark com security scope falhou, tentando comum: \(error.localizedDescription, privacy: .public)")
            do {
                return try url.bookmarkData()
            } catch {
                logger.error("Bookmark comum também falhou: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    /// Lê um PDF ou Markdown (total de páginas/seções, título, bookmark).
    /// Roda fora da thread principal: arquivo grande ou ainda baixando do
    /// iCloud não trava a janela. O arquivo nunca é copiado nem alterado.
    private static func readFileInfo(url: URL) -> ImportedFileInfo? {
        guard let kind = BookKind.forFileExtension(url.pathExtension) else {
            return nil
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let pageCount: Int
        let metadataTitle: String?
        switch kind {
        case .pdf:
            guard let document = PDFDocument(url: url), document.pageCount > 0,
                  !document.isLocked else {
                return nil
            }
            pageCount = document.pageCount
            metadataTitle = document.documentAttributes?[
                PDFDocumentAttribute.titleAttribute] as? String
        case .markdown:
            guard let attributes = try? FileManager.default
                    .attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber,
                  size.intValue > 0, size.intValue <= maximumMarkdownBytes,
                  let data = try? Data(contentsOf: url),
                  let text = MarkdownParser.decodeText(data) else {
                return nil
            }
            let document = MarkdownParser.parse(text)
            // MD vazio (ou só front matter) não entra, como PDF vazio.
            guard document.hasVisibleContent else {
                return nil
            }
            pageCount = document.sections.count
            metadataTitle = document.title
        }
        return ImportedFileInfo(
            url: url,
            canonicalPath: url.resolvingSymlinksInPath().path,
            pageCount: pageCount,
            title: StudyLogic.bookTitle(
                metadataTitle: metadataTitle,
                fileBaseName: url.deletingPathExtension().lastPathComponent),
            bookmark: makeBookmark(url: url),
            kind: kind
        )
    }

    /// Importa os arquivos (PDF e Markdown) sem travar a interface: a leitura roda em segundo
    /// plano e o resultado é aplicado na thread principal. A conclusão
    /// recebe os nomes que falharam e o id do primeiro livro importado (ou
    /// já existente), para quem chamou poder abri-lo.
    func importURLs(_ urls: [URL],
                    completion: @escaping (_ failures: [String], _ firstBookID: UUID?) -> Void) {
        guard !urls.isEmpty else {
            completion([], nil)
            return
        }
        activeImports += 1
        isImporting = true
        importProgress = ImportProgress(current: 1, total: urls.count,
                                        fileName: urls[0].lastPathComponent,
                                        organizing: false)
        Task.detached(priority: .userInitiated) { [weak self] in
            var infos: [ImportedFileInfo] = []
            var failed: [String] = []
            for (index, url) in urls.enumerated() {
                // Etapa visível antes de ler cada arquivo: nome e N de M.
                await MainActor.run { [weak self] in
                    self?.importProgress = ImportProgress(
                        current: index + 1, total: urls.count,
                        fileName: url.lastPathComponent, organizing: false)
                }
                if let info = Self.readFileInfo(url: url) {
                    infos.append(info)
                } else {
                    failed.append(url.lastPathComponent)
                }
            }
            await MainActor.run { [weak self] in
                self?.importProgress = ImportProgress(
                    current: urls.count, total: urls.count,
                    fileName: "", organizing: true)
            }
            await MainActor.run {
                guard let self else { return }
                let firstID = self.applyImported(infos)
                self.activeImports = max(0, self.activeImports - 1)
                self.isImporting = self.activeImports > 0
                if !self.isImporting {
                    self.importProgress = nil
                }
                completion(failed, firstID)
            }
        }
    }

    /// Aplica na biblioteca o que foi lido em segundo plano, deduplicando por
    /// caminho canônico (contra a biblioteca e dentro do próprio lote).
    private func applyImported(_ infos: [ImportedFileInfo]) -> UUID? {
        var firstID: UUID?
        // Caminhos canônicos pré-calculados: importar N arquivos não resolve
        // symlinks da biblioteca inteira N vezes.
        var canonicalPaths = data.books.map {
            URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path
        }
        for info in infos {
            if let index = canonicalPaths.firstIndex(of: info.canonicalPath) {
                // Já existe: só atualiza o acesso, sem zerar o progresso.
                data.books[index].bookmarkData = info.bookmark
                data.books[index].totalPages = info.pageCount
                data.books[index].kind = info.kind
                Self.clampToTotalPages(&data.books[index])
                thumbnailCache[data.books[index].id] = nil
                failedThumbnails.remove(data.books[index].id)
                if firstID == nil { firstID = data.books[index].id }
                continue
            }
            let book = Book(
                title: info.title,
                fileName: info.url.lastPathComponent,
                path: info.url.path,
                bookmarkData: info.bookmark,
                totalPages: info.pageCount,
                kind: info.kind
            )
            data.books.append(book)
            canonicalPaths.append(info.canonicalPath)
            if firstID == nil { firstID = book.id }
        }
        save()
        return firstID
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

    /// Renomeia o livro (título vazio é ignorado). O título novo aparece em
    /// todo lugar: biblioteca, barra lateral, leitor e origem dos cartões.
    func renameBook(id: UUID, title: String) {
        // Postel: espaços e quebras repetidas são arrumados, não recusados.
        let clean = StudyLogic.cleanedTitle(title)
        guard !clean.isEmpty else { return }
        updateBook(id: id) { $0.title = clean }
    }

    /// Reaponta um livro para um novo local do arquivo, mantendo todo o
    /// progresso. A leitura roda fora da thread principal; a conclusão
    /// recebe se deu certo. O arquivo novo precisa ser do mesmo tipo:
    /// trocar PDF por Markdown misturaria páginas com seções.
    func relinkBook(id: UUID, to url: URL, completion: @escaping (Bool) -> Void) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let info = Self.readFileInfo(url: url)
            await MainActor.run {
                guard let self, let info,
                      let current = self.book(id: id), current.kind == info.kind else {
                    completion(false)
                    return
                }
                // Relink para o arquivo de outro livro criaria dois progressos
                // para o mesmo arquivo; recusa (a tela mostra o alerta de falha).
                let duplicatesOther = self.data.books.contains {
                    $0.id != id
                        && URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path
                            == info.canonicalPath
                }
                guard !duplicatesOther else {
                    completion(false)
                    return
                }
                self.updateBook(id: id) { book in
                    book.path = url.path
                    book.fileName = url.lastPathComponent
                    book.bookmarkData = info.bookmark
                    book.totalPages = info.pageCount
                    Self.clampToTotalPages(&book)
                }
                self.thumbnailCache[id] = nil
                self.failedThumbnails.remove(id)
                completion(true)
            }
        }
    }


    /// Resolve o URL atual do arquivo (segue o arquivo se ele for movido/renomeado).
    func resolveURL(for book: Book) -> URL? {
        Self.resolveURLInfo(for: book)?.url
    }

    /// Versão sem estado, para resolver fora da thread principal (capa na
    /// grade não pode travar a rolagem resolvendo bookmark na main).
    static func resolveURL(for book: Book) -> URL? {
        resolveURLInfo(for: book)?.url
    }

    /// Como `resolveURL`, mas avisa se o bookmark está vencido (stale) e
    /// precisa ser recriado antes que pare de resolver.
    func resolveURLInfo(for book: Book) -> (url: URL, bookmarkIsStale: Bool)? {
        Self.resolveURLInfo(for: book)
    }

    static func resolveURLInfo(for book: Book) -> (url: URL, bookmarkIsStale: Bool)? {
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
    /// O total de páginas/seções vem de quem já abriu o documento no leitor
    /// (`knownTotalPages`), para o arquivo não ser lido duas vezes ao abrir;
    /// sem ele, só caminho/bookmark são atualizados.
    func refreshResolvedFile(id: UUID, url: URL, bookmarkIsStale: Bool,
                             knownTotalPages: Int? = nil) {
        guard let book = book(id: id) else { return }
        var newBookmark: Data?
        if bookmarkIsStale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                newBookmark = try url.bookmarkData(options: [.withSecurityScope],
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil)
            } catch {
                Self.logger.error("Recriar bookmark falhou, tentando comum: \(error.localizedDescription, privacy: .public)")
                do {
                    newBookmark = try url.bookmarkData()
                } catch {
                    Self.logger.error("Bookmark comum também falhou: \(error.localizedDescription, privacy: .public)")
                    newBookmark = nil
                }
            }
        }
        let realTotal = knownTotalPages ?? 0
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
            book.bookmarks.append(BookmarkItem(
                page: page, label: "\(book.unitNameCapitalized) \(page + 1)"))
            book.bookmarks.sort { $0.page < $1.page }
        }
    }

    /// Marcador liga/desliga no mesmo botão: clicar de novo tira, com
    /// reflexo imediato no ícone (antes o segundo clique não fazia nada).
    func toggleBookmark(id: UUID, page: Int) {
        guard let book = book(id: id), isValidPage(book, page) else { return }
        if let existing = book.bookmarks.first(where: { $0.page == page }) {
            deleteBookmark(id: id, bookmarkID: existing.id)
        } else {
            addBookmark(id: id, page: page)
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

    /// Desfaz a última revisão: restaura o cartão exatamente como estava
    /// antes da nota e devolve o contador de revisões do dia em que ela
    /// aconteceu. Falso se o cartão não existe mais.
    @discardableResult
    func undoReview(previousCard: Flashcard, reviewedOn dayKey: String) -> Bool {
        guard let index = data.flashcards.firstIndex(where: { $0.id == previousCard.id }) else {
            return false
        }
        data.flashcards[index] = previousCard
        if let activity = data.activity[dayKey] {
            data.activity[dayKey] = StudyLogic.activityAfterUndoingReview(activity)
        }
        flushSave()
        return true
    }
}
