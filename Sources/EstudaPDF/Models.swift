import Foundation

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
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 0
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Página \(page + 1)"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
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
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 0
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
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

    enum CodingKeys: String, CodingKey {
        case id, title, fileName, path, bookmarkData, totalPages, lastPage,
             furthestPage, studiedPages, exercisesDone, bookmarks, notes,
             addedAt, lastOpenedAt
    }

    init(id: UUID = UUID(), title: String, fileName: String, path: String,
         bookmarkData: Data? = nil, totalPages: Int) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.path = path
        self.bookmarkData = bookmarkData
        self.totalPages = totalPages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Sem título"
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
        totalPages = try c.decodeIfPresent(Int.self, forKey: .totalPages) ?? 0
        lastPage = try c.decodeIfPresent(Int.self, forKey: .lastPage) ?? 0
        furthestPage = try c.decodeIfPresent(Int.self, forKey: .furthestPage) ?? 0
        studiedPages = try c.decodeIfPresent([Int].self, forKey: .studiedPages) ?? []
        exercisesDone = try c.decodeIfPresent(Int.self, forKey: .exercisesDone) ?? 0
        bookmarks = try c.decodeIfPresent([BookmarkItem].self, forKey: .bookmarks) ?? []
        notes = try c.decodeIfPresent([PageNote].self, forKey: .notes) ?? []
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
    }

    /// Progresso de leitura (pela página mais distante), 0...1
    var readingProgress: Double {
        guard totalPages > 0 else { return 0 }
        return min(1, Double(furthestPage + 1) / Double(totalPages))
    }

    /// Progresso de estudo (páginas marcadas), 0...1
    var studiedProgress: Double {
        guard totalPages > 0 else { return 0 }
        return min(1, Double(studiedPages.count) / Double(totalPages))
    }

    func isStudied(_ page: Int) -> Bool {
        studiedPages.contains(page)
    }
}

struct DayActivity: Codable, Equatable {
    var pages: Int = 0
    var minutes: Int = 0
    /// Chaves "livroID:página" já contadas hoje, para não contar a mesma página duas vezes.
    var visited: [String] = []

    enum CodingKeys: String, CodingKey { case pages, minutes, visited }

    init(pages: Int = 0, minutes: Int = 0, visited: [String] = []) {
        self.pages = pages
        self.minutes = minutes
        self.visited = visited
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = try c.decodeIfPresent(Int.self, forKey: .pages) ?? 0
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 0
        visited = try c.decodeIfPresent([String].self, forKey: .visited) ?? []
    }
}

struct AppSettings: Codable, Equatable {
    var dailyPageGoal: Int = 10
    var dailyMinuteGoal: Int = 30
    var focusMinutes: Int = 25
    var breakMinutes: Int = 5

    enum CodingKeys: String, CodingKey {
        case dailyPageGoal, dailyMinuteGoal, focusMinutes, breakMinutes
    }

    init(dailyPageGoal: Int = 10, dailyMinuteGoal: Int = 30,
         focusMinutes: Int = 25, breakMinutes: Int = 5) {
        self.dailyPageGoal = dailyPageGoal
        self.dailyMinuteGoal = dailyMinuteGoal
        self.focusMinutes = focusMinutes
        self.breakMinutes = breakMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dailyPageGoal = try c.decodeIfPresent(Int.self, forKey: .dailyPageGoal) ?? 10
        dailyMinuteGoal = try c.decodeIfPresent(Int.self, forKey: .dailyMinuteGoal) ?? 30
        focusMinutes = try c.decodeIfPresent(Int.self, forKey: .focusMinutes) ?? 25
        breakMinutes = try c.decodeIfPresent(Int.self, forKey: .breakMinutes) ?? 5
    }
}

struct LibraryData: Codable {
    var books: [Book] = []
    var activity: [String: DayActivity] = [:]   // chave: "yyyy-MM-dd"
    var settings: AppSettings = AppSettings()

    enum CodingKeys: String, CodingKey { case books, activity, settings }

    init(books: [Book] = [], activity: [String: DayActivity] = [:],
         settings: AppSettings = AppSettings()) {
        self.books = books
        self.activity = activity
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        books = try c.decodeIfPresent([Book].self, forKey: .books) ?? []
        activity = try c.decodeIfPresent([String: DayActivity].self, forKey: .activity) ?? [:]
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
    }
}

enum DayKey {
    static func string(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone.current
        return formatter.string(from: date)
    }

    static var today: String { string(for: Date()) }
}
