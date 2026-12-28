import Foundation

/// Decodifica um elemento sem derrubar o array inteiro se ele estiver
/// malformado: o elemento ruim vira `nil` e é descartado, o resto sobrevive.
struct FailableDecodable<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: Decoder) throws {
        value = try? Element(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// Como `decodeIfPresent`, mas um campo com tipo errado (JSON editado à
    /// mão, versão futura, corrupção parcial) vira o padrão em vez de
    /// derrubar o elemento — ou a biblioteca — inteiro.
    func decodeOrDefault<T: Decodable>(_ type: T.Type,
                                       forKey key: Key,
                                       default defaultValue: @autoclosure () -> T) -> T {
        guard let value = try? decodeIfPresent(type, forKey: key) else {
            return defaultValue()
        }
        return value
    }

    /// Variante para campos opcionais: ausente, `null` ou tipo errado viram nil.
    func decodeOptionalOrNil<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

// Os init(from:) abaixo usam decodeIfPresent com valores padrão de propósito:
// se uma versão futura adicionar um campo novo, o JSON antigo continua
// decodificando em vez de apagar a biblioteca inteira.

struct BookmarkItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var page: Int          // índice base 0
    var label: String
    var createdAt: Date = Date()

    enum CodingKeys: String, CodingKey { case id, page, label, createdAt }

    init(id: UUID = UUID(), page: Int, label: String, createdAt: Date = Date()) {
        self.id = id
        self.page = page
        self.label = label
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeOrDefault(UUID.self, forKey: .id, default: UUID())
        page = c.decodeOrDefault(Int.self, forKey: .page, default: 0)
        // Sem `page + 1` direto: página corrompida em Int.max estouraria aqui.
        label = c.decodeOrDefault(String.self, forKey: .label,
                                  default: "Página \(page.addingReportingOverflow(1).partialValue)")
        createdAt = c.decodeOrDefault(Date.self, forKey: .createdAt, default: Date())
    }
}

struct PageNote: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var page: Int          // índice base 0
    var text: String
    var updatedAt: Date = Date()

    enum CodingKeys: String, CodingKey { case id, page, text, updatedAt }

    init(id: UUID = UUID(), page: Int, text: String, updatedAt: Date = Date()) {
        self.id = id
        self.page = page
        self.text = text
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeOrDefault(UUID.self, forKey: .id, default: UUID())
        page = c.decodeOrDefault(Int.self, forKey: .page, default: 0)
        text = c.decodeOrDefault(String.self, forKey: .text, default: "")
        updatedAt = c.decodeOrDefault(Date.self, forKey: .updatedAt, default: Date())
    }
}

/// Tipo do arquivo do livro. Para Markdown, os campos de página do `Book`
/// guardam SEÇÕES (títulos do documento): `totalPages` é o total de seções,
/// `lastPage` a seção onde parou, `studiedPages` as seções estudadas e
/// marcadores/notas apontam para seções. Reusar os campos mantém progresso,
/// meta diária, marcadores, notas e origem de flashcard funcionando sem
/// duplicar a lógica — só o rótulo muda ("página" × "seção").
enum BookKind: String, Codable, Equatable {
    case pdf
    case markdown

    /// Extensões aceitas na importação, abertura externa e arrastar.
    static func forFileExtension(_ ext: String) -> BookKind? {
        switch ext.lowercased() {
        case "pdf": return .pdf
        case "md", "markdown": return .markdown
        default: return nil
        }
    }
}

struct Book: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var fileName: String
    var path: String
    var bookmarkData: Data?
    var totalPages: Int
    var lastPage: Int = 0          // onde parou (base 0)
    var furthestPage: Int = 0      // página mais distante alcançada
    var studiedPages: [Int] = []   // páginas marcadas como estudadas
    var exercisesDone: Int = 0
    var bookmarks: [BookmarkItem] = []
    var notes: [PageNote] = []
    var addedAt: Date = Date()
    var lastOpenedAt: Date?
    /// Livro de biblioteca antiga (sem o campo) é PDF.
    var kind: BookKind = .pdf

    enum CodingKeys: String, CodingKey {
        case id, title, fileName, path, bookmarkData, totalPages, lastPage,
             furthestPage, studiedPages, exercisesDone, bookmarks, notes,
             addedAt, lastOpenedAt, kind
    }

    init(id: UUID = UUID(), title: String, fileName: String, path: String,
         bookmarkData: Data? = nil, totalPages: Int, kind: BookKind = .pdf) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.path = path
        self.bookmarkData = bookmarkData
        self.totalPages = totalPages
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeOrDefault(UUID.self, forKey: .id, default: UUID())
        title = c.decodeOrDefault(String.self, forKey: .title, default: "Sem título")
        fileName = c.decodeOrDefault(String.self, forKey: .fileName, default: "")
        path = c.decodeOrDefault(String.self, forKey: .path, default: "")
        bookmarkData = c.decodeOptionalOrNil(Data.self, forKey: .bookmarkData)
        totalPages = c.decodeOrDefault(Int.self, forKey: .totalPages, default: 0)
        lastPage = c.decodeOrDefault(Int.self, forKey: .lastPage, default: 0)
        furthestPage = c.decodeOrDefault(Int.self, forKey: .furthestPage, default: 0)
        studiedPages = c.decodeOrDefault([Int].self, forKey: .studiedPages, default: [])
        exercisesDone = c.decodeOrDefault(Int.self, forKey: .exercisesDone, default: 0)
        bookmarks = c.decodeOrDefault([FailableDecodable<BookmarkItem>].self, forKey: .bookmarks, default: []).compactMap(\.value)
        notes = c.decodeOrDefault([FailableDecodable<PageNote>].self, forKey: .notes, default: []).compactMap(\.value)
        addedAt = c.decodeOrDefault(Date.self, forKey: .addedAt, default: Date())
        lastOpenedAt = c.decodeOptionalOrNil(Date.self, forKey: .lastOpenedAt)
        // Ausente (biblioteca anterior ao Markdown) ou valor desconhecido
        // viram PDF, sem derrubar o livro.
        kind = c.decodeOrDefault(BookKind.self, forKey: .kind, default: .pdf)
    }

    var isMarkdown: Bool { kind == .markdown }

    /// Unidade de progresso para os rótulos da tela.
    var unitName: String { isMarkdown ? "seção" : "página" }
    var unitNamePlural: String { isMarkdown ? "seções" : "páginas" }
    var unitNameCapitalized: String { isMarkdown ? "Seção" : "Página" }

    /// Progresso de leitura (pela página mais distante), 0...1
    var readingProgress: Double {
        // `furthestPage` corrompido em Int.max não pode estourar no +1:
        // quem já passou do total está em 100% sem precisar somar.
        StudyLogic.progress(numerator: furthestPage >= totalPages ? totalPages : furthestPage + 1,
                            denominator: totalPages)
    }

    /// Páginas estudadas que existem no arquivo atual. Itens além do total
    /// (PDF substituído por edição mais curta) ficam guardados, mas fora da
    /// contagem, para o progresso nunca passar de 100%.
    var visibleStudiedCount: Int {
        guard totalPages > 0 else { return studiedPages.count }
        return studiedPages.reduce(0) { $0 + ($1 < totalPages ? 1 : 0) }
    }

    /// Marcadores dentro do arquivo atual (os demais ficam guardados).
    var visibleBookmarks: [BookmarkItem] {
        guard totalPages > 0 else { return bookmarks }
        return bookmarks.filter { $0.page < totalPages }
    }

    /// Notas dentro do arquivo atual (as demais ficam guardadas).
    var visibleNotes: [PageNote] {
        guard totalPages > 0 else { return notes }
        return notes.filter { $0.page < totalPages }
    }

    /// Progresso de estudo (páginas marcadas), 0...1
    var studiedProgress: Double {
        StudyLogic.progress(numerator: visibleStudiedCount, denominator: totalPages)
    }

    func isStudied(_ page: Int) -> Bool {
        studiedPages.contains(page)
    }
}

/// Cartão de revisão espaçada. `bookID`/`page` guardam a origem quando o
/// cartão nasceu de um trecho selecionado no leitor.
struct Flashcard: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var bookID: UUID?
    var front: String
    var back: String
    var page: Int?             // página de origem, base 0
    var createdAt: Date = Date()
    var dueDate: Date = Date()
    var intervalDays: Int = 0
    var easeFactor: Double = SpacedRepetition.defaultEaseFactor
    var repetitions: Int = 0
    var lapses: Int = 0

    enum CodingKeys: String, CodingKey {
        case id, bookID, front, back, page, createdAt, dueDate,
             intervalDays, easeFactor, repetitions, lapses
    }

    init(id: UUID = UUID(), bookID: UUID? = nil, front: String, back: String,
         page: Int? = nil, createdAt: Date = Date(), dueDate: Date = Date(),
         intervalDays: Int = 0,
         easeFactor: Double = SpacedRepetition.defaultEaseFactor,
         repetitions: Int = 0, lapses: Int = 0) {
        self.id = id
        self.bookID = bookID
        self.front = front
        self.back = back
        self.page = page
        self.createdAt = createdAt
        self.dueDate = dueDate
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
        self.repetitions = repetitions
        self.lapses = lapses
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeOrDefault(UUID.self, forKey: .id, default: UUID())
        bookID = c.decodeOptionalOrNil(UUID.self, forKey: .bookID)
        front = c.decodeOrDefault(String.self, forKey: .front, default: "")
        back = c.decodeOrDefault(String.self, forKey: .back, default: "")
        page = c.decodeOptionalOrNil(Int.self, forKey: .page)
        createdAt = c.decodeOrDefault(Date.self, forKey: .createdAt, default: Date())
        dueDate = c.decodeOrDefault(Date.self, forKey: .dueDate, default: createdAt)
        intervalDays = c.decodeOrDefault(Int.self, forKey: .intervalDays, default: 0)
        easeFactor = c.decodeOrDefault(Double.self, forKey: .easeFactor,
                                       default: SpacedRepetition.defaultEaseFactor)
        repetitions = c.decodeOrDefault(Int.self, forKey: .repetitions, default: 0)
        lapses = c.decodeOrDefault(Int.self, forKey: .lapses, default: 0)
    }
}

struct DayActivity: Codable, Equatable {
    var pages: Int = 0
    var minutes: Int = 0
    /// Flashcards revisados no dia; contam para a sequência de estudo.
    var reviews: Int = 0
    /// Chaves "livroID:página" já contadas hoje, para não contar a mesma página duas vezes.
    var visited: [String] = []

    enum CodingKeys: String, CodingKey { case pages, minutes, reviews, visited }

    init(pages: Int = 0, minutes: Int = 0, reviews: Int = 0, visited: [String] = []) {
        self.pages = pages
        self.minutes = minutes
        self.reviews = reviews
        self.visited = visited
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = c.decodeOrDefault(Int.self, forKey: .pages, default: 0)
        minutes = c.decodeOrDefault(Int.self, forKey: .minutes, default: 0)
        reviews = c.decodeOrDefault(Int.self, forKey: .reviews, default: 0)
        visited = c.decodeOrDefault([String].self, forKey: .visited, default: [])
    }
}

struct AppSettings: Codable, Equatable {
    var dailyPageGoal: Int = 10
    var dailyMinuteGoal: Int = 30
    var focusMinutes: Int = 25
    var breakMinutes: Int = 5
    /// Minutos (leitura e Pomodoro) só contam com entrada recente do
    /// usuário. Desligado, volta o comportamento original: leitura conta
    /// com o app ativo e o Pomodoro credita o tempo decorrido.
    var requireActivityForMinutes: Bool = true
    /// Limiar de ociosidade em segundos (só vale com a opção acima ligada).
    var idleThresholdSeconds: Int = 120

    enum CodingKeys: String, CodingKey {
        case dailyPageGoal, dailyMinuteGoal, focusMinutes, breakMinutes
        case requireActivityForMinutes, idleThresholdSeconds
    }

    init(dailyPageGoal: Int = 10, dailyMinuteGoal: Int = 30,
         focusMinutes: Int = 25, breakMinutes: Int = 5,
         requireActivityForMinutes: Bool = true,
         idleThresholdSeconds: Int = 120) {
        self.dailyPageGoal = dailyPageGoal
        self.dailyMinuteGoal = dailyMinuteGoal
        self.focusMinutes = focusMinutes
        self.breakMinutes = breakMinutes
        self.requireActivityForMinutes = requireActivityForMinutes
        self.idleThresholdSeconds = idleThresholdSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dailyPageGoal = c.decodeOrDefault(Int.self, forKey: .dailyPageGoal, default: 10)
        dailyMinuteGoal = c.decodeOrDefault(Int.self, forKey: .dailyMinuteGoal, default: 30)
        focusMinutes = c.decodeOrDefault(Int.self, forKey: .focusMinutes, default: 25)
        breakMinutes = c.decodeOrDefault(Int.self, forKey: .breakMinutes, default: 5)
        // library.json anterior a estes campos abre com os padrões.
        requireActivityForMinutes = c.decodeOrDefault(
            Bool.self, forKey: .requireActivityForMinutes, default: true)
        idleThresholdSeconds = c.decodeOrDefault(
            Int.self, forKey: .idleThresholdSeconds, default: 120)
    }
}

struct LibraryData: Codable {
    /// Versão do formato do JSON. Arquivo da v1 (sem o campo) decodifica como 1
    /// e é promovido para 2 na sanitização ao carregar.
    var schemaVersion: Int = 2
    var books: [Book] = []
    var flashcards: [Flashcard] = []
    var activity: [String: DayActivity] = [:]   // chave: "yyyy-MM-dd"
    var settings: AppSettings = AppSettings()

    enum CodingKeys: String, CodingKey {
        case schemaVersion, books, flashcards, activity, settings
    }

    init(schemaVersion: Int = 2, books: [Book] = [], flashcards: [Flashcard] = [],
         activity: [String: DayActivity] = [:],
         settings: AppSettings = AppSettings()) {
        self.schemaVersion = schemaVersion
        self.books = books
        self.flashcards = flashcards
        self.activity = activity
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.decodeOrDefault(Int.self, forKey: .schemaVersion, default: 1)
        // Elemento malformado é descartado sem derrubar a biblioteca inteira.
        books = c.decodeOrDefault([FailableDecodable<Book>].self, forKey: .books, default: [])
            .compactMap(\.value)
        flashcards = c.decodeOrDefault([FailableDecodable<Flashcard>].self, forKey: .flashcards, default: [])
            .compactMap(\.value)
        activity = c.decodeOrDefault([String: FailableDecodable<DayActivity>].self,
                                     forKey: .activity, default: [:])
            .compactMapValues(\.value)
        settings = c.decodeOrDefault(AppSettings.self, forKey: .settings, default: AppSettings())
    }
}

enum DayKey {
    /// Chave "yyyy-MM-dd" no fuso do calendário, sem criar DateFormatter a
    /// cada chamada (isto roda várias vezes por renderização).
    static func string(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d",
                      parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static var today: String { string(for: Date()) }
}
