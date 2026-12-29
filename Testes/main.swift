import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Suíte executável da lógica pura do EstudaPDF.
// Compila junto com os arquivos reais do app (Models.swift, StudyLogic.swift,
// SpacedRepetition.swift) — nenhuma lógica é duplicada aqui.
// Sai com código != 0 se qualquer verificação falhar.

var checks = 0
var failures = 0

func check(_ name: String, _ condition: Bool) {
    checks += 1
    if condition {
        print("ok - \(name)")
    } else {
        failures += 1
        print("FALHOU - \(name)")
    }
}

func checkEqual<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
    check("\(name) (esperado \(expected), obtido \(actual))", actual == expected)
}

func checkClose(_ name: String, _ actual: Double, _ expected: Double, tolerance: Double = 0.0001) {
    check("\(name) (esperado \(expected), obtido \(actual))", abs(actual - expected) <= tolerance)
}

var utcCalendar = Calendar(identifier: .gregorian)
utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12,
          calendar: Calendar = utcCalendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

func decodeLibrary(_ json: String) -> LibraryData? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(LibraryData.self, from: Data(json.utf8))
}

// MARK: - Decode tolerante

let oldJSON = """
{
  "books": [
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "title": "Kotlin",
      "fileName": "kotlin.pdf",
      "path": "/tmp/kotlin.pdf",
      "totalPages": 148,
      "lastPage": 10,
      "furthestPage": 20,
      "studiedPages": [0, 1, 2],
      "exercisesDone": 5,
      "bookmarks": [{"page": 3, "label": "Página 4"}],
      "notes": [{"page": 2, "text": "revisar"}],
      "addedAt": "2026-12-15T12:00:00Z"
    }
  ],
  "activity": {
    "2026-12-16": {"pages": 4, "minutes": 30, "visited": ["a:1"]}
  },
  "settings": {"dailyPageGoal": 12}
}
"""
if let old = decodeLibrary(oldJSON) {
    check("JSON antigo (v4) decodifica", true)
    checkEqual("JSON antigo sem schemaVersion vira 1", old.schemaVersion, 1)
    checkEqual("JSON antigo sem flashcards abre vazio", old.flashcards.count, 0)
    checkEqual("JSON antigo preserva o livro", old.books.first?.title, "Kotlin")
    checkEqual("JSON antigo preserva progresso", old.books.first?.lastPage, 10)
    checkEqual("atividade antiga sem reviews vira 0", old.activity["2026-12-16"]?.reviews, 0)
    checkEqual("settings parcial usa padrão no resto", old.settings.focusMinutes, 25)
    check("settings antigo: atividade exigida por padrão", old.settings.requireActivityForMinutes)
    checkEqual("settings antigo: limiar padrão 120s", old.settings.idleThresholdSeconds, 120)
    let promoted = StudyLogic.sanitized(old)
    checkEqual("sanitização promove schema para 2", promoted.schemaVersion, 2)
} else {
    check("JSON antigo (v4) decodifica", false)
}

let malformedJSON = """
{
  "schemaVersion": 2,
  "books": [
    {"id": 12345, "title": "Quebrado", "totalPages": "muitas"},
    {"title": "Bom", "fileName": "bom.pdf", "path": "/tmp/bom.pdf", "totalPages": 10,
     "bookmarks": [{"page": "três"}, {"page": 1, "label": "Página 2"}],
     "notes": [42, {"page": 0, "text": "ok"}]}
  ],
  "flashcards": [
    {"front": 99, "back": "x"},
    {"front": "Pergunta?", "back": "Resposta"}
  ]
}
"""
if let decoded = decodeLibrary(malformedJSON) {
    check("elemento malformado não derruba a biblioteca", true)
    // Campo com tipo errado vira o padrão e o elemento sobrevive:
    // perder o livro/cartão inteiro por um campo seria pior.
    checkEqual("livro com campos errados sobrevive com padrões",
               decoded.books.map(\.title), ["Quebrado", "Bom"])
    checkEqual("totalPages com tipo errado vira 0", decoded.books.first?.totalPages, 0)
    checkEqual("marcador com página errada vira página 0",
               decoded.books.last?.bookmarks.map(\.page), [0, 1])
    checkEqual("nota escalar é descartada, a válida fica",
               decoded.books.last?.notes.count, 1)
    checkEqual("flashcard com frente errada sobrevive vazio",
               decoded.flashcards.map(\.front), ["", "Pergunta?"])
} else {
    check("elemento malformado não derruba a biblioteca", false)
}

// Round-trip completo, incluindo flashcard e reviews.
let bookID = UUID()
let original = LibraryData(
    books: [Book(id: bookID, title: "Rust", fileName: "rust.pdf",
                 path: "/tmp/rust.pdf", totalPages: 146)],
    flashcards: [Flashcard(bookID: bookID, front: "O que é ownership?",
                           back: "Cada valor tem um dono.", page: 12,
                           intervalDays: 3, easeFactor: 2.35,
                           repetitions: 2, lapses: 1)],
    activity: ["2026-12-16": DayActivity(pages: 3, minutes: 25, reviews: 7)],
    settings: AppSettings(dailyPageGoal: 15, dailyMinuteGoal: 45,
                          focusMinutes: 50, breakMinutes: 10)
)
do {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let raw = try encoder.encode(original)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let restored = try decoder.decode(LibraryData.self, from: raw)
    checkEqual("round-trip schemaVersion", restored.schemaVersion, 2)
    checkEqual("round-trip livro", restored.books.first?.id, bookID)
    checkEqual("round-trip flashcard frente", restored.flashcards.first?.front, "O que é ownership?")
    checkEqual("round-trip flashcard página", restored.flashcards.first?.page, 12)
    checkEqual("round-trip flashcard intervalo", restored.flashcards.first?.intervalDays, 3)
    checkClose("round-trip flashcard ease", restored.flashcards.first?.easeFactor ?? 0, 2.35)
    checkEqual("round-trip reviews do dia", restored.activity["2026-12-16"]?.reviews, 7)
    checkEqual("round-trip settings", restored.settings.focusMinutes, 50)
} catch {
    check("round-trip completo (\(error))", false)
}

// MARK: - DayKey

checkEqual("DayKey formata yyyy-MM-dd",
           DayKey.string(for: date(2026, 12, 16, 23), calendar: utcCalendar),
           "2026-12-16")
checkEqual("DayKey respeita o fuso do calendário",
           DayKey.string(for: date(2026, 1, 1, 2), calendar: {
               var cal = Calendar(identifier: .gregorian)
               cal.timeZone = TimeZone(secondsFromGMT: -3 * 3600)!
               return cal
           }()),
           "2025-12-31")

// MARK: - Streak

let today = date(2026, 12, 16)
func streak(_ activity: [String: DayActivity]) -> Int {
    StudyLogic.streak(activity: activity, today: today, calendar: utcCalendar)
}
checkEqual("streak sem atividade", streak([:]), 0)
checkEqual("streak só hoje", streak(["2026-12-16": DayActivity(pages: 1)]), 1)
checkEqual("streak hoje+ontem+anteontem", streak([
    "2026-12-16": DayActivity(minutes: 10),
    "2026-12-15": DayActivity(pages: 2),
    "2026-12-14": DayActivity(reviews: 3),
]), 3)
checkEqual("streak conta a partir de ontem se hoje ainda não estudou", streak([
    "2026-12-15": DayActivity(pages: 1),
    "2026-12-14": DayActivity(pages: 1),
]), 2)
checkEqual("streak quebra com dia vazio no meio", streak([
    "2026-12-16": DayActivity(pages: 1),
    "2026-12-14": DayActivity(pages: 1),
]), 1)
checkEqual("streak quebra se ontem e hoje vazios", streak([
    "2026-12-14": DayActivity(pages: 1),
]), 0)
checkEqual("streak atravessa virada de mês", StudyLogic.streak(activity: [
    "2026-12-01": DayActivity(pages: 1),
    "2026-11-30": DayActivity(pages: 1),
    "2026-11-29": DayActivity(pages: 1),
], today: date(2026, 12, 1), calendar: utcCalendar), 3)
checkEqual("dia só com reviews conta para o streak", streak([
    "2026-12-16": DayActivity(reviews: 5),
]), 1)

// Poda de atividade antiga
let pruned = StudyLogic.prunedActivity([
    "2025-01-01": DayActivity(pages: 1),
    "2026-12-16": DayActivity(pages: 1),
], today: today, calendar: utcCalendar, retentionDays: 400)
checkEqual("poda remove atividade além da retenção", pruned.count, 1)
check("poda mantém o dia recente", pruned["2026-12-16"] != nil)

// MARK: - Progresso, clamp e sanitização

checkClose("progresso metade", StudyLogic.progress(numerator: 5, denominator: 10), 0.5)
checkClose("progresso tem piso 0", StudyLogic.progress(numerator: -3, denominator: 10), 0)
checkClose("progresso tem teto 1", StudyLogic.progress(numerator: 30, denominator: 10), 1)
checkClose("progresso denominador zero", StudyLogic.progress(numerator: 5, denominator: 0), 0)

var clampBook = Book(title: "X", fileName: "x.pdf", path: "/tmp/x.pdf", totalPages: 10)
clampBook.lastPage = 300
clampBook.furthestPage = -5
clampBook.studiedPages = [3, 3, 1, 99, -1]
clampBook.exercisesDone = -2
clampBook.bookmarks = [BookmarkItem(page: 50, label: "fora"),
                       BookmarkItem(page: 2, label: "dentro",
                                    createdAt: Date(timeIntervalSince1970: 1_000)),
                       BookmarkItem(page: 2, label: "duplicado",
                                    createdAt: Date(timeIntervalSince1970: 2_000))]
clampBook.notes = [PageNote(page: 99, text: "fora"), PageNote(page: 0, text: "dentro")]
StudyLogic.clampBook(&clampBook)
checkEqual("clamp lastPage", clampBook.lastPage, 9)
checkEqual("clamp furthestPage", clampBook.furthestPage, 0)
checkEqual("clamp studiedPages dedupe+ordem, preserva além do total", clampBook.studiedPages, [1, 3, 99])
checkEqual("clamp exercisesDone", clampBook.exercisesDone, 0)
checkEqual("clamp marcadores preserva além do total", clampBook.bookmarks.map(\.label), ["dentro", "fora"])
checkEqual("clamp notas preserva além do total", clampBook.notes.map(\.text), ["dentro", "fora"])

// Desempate da deduplicação: marcador mais antigo e nota mais recente ficam.
var dedupeBook = Book(title: "D", fileName: "d.pdf", path: "/tmp/d.pdf", totalPages: 10)
let dedupeOld = Date(timeIntervalSince1970: 1_000)
let dedupeNew = Date(timeIntervalSince1970: 2_000)
dedupeBook.bookmarks = [BookmarkItem(page: 1, label: "novo", createdAt: dedupeNew),
                        BookmarkItem(page: 1, label: "antigo", createdAt: dedupeOld)]
dedupeBook.notes = [PageNote(page: 1, text: "velha", updatedAt: dedupeOld),
                    PageNote(page: 1, text: "nova", updatedAt: dedupeNew)]
StudyLogic.clampBook(&dedupeBook)
checkEqual("clamp dedupe marcador mais antigo", dedupeBook.bookmarks.map(\.label), ["antigo"])
checkEqual("clamp dedupe nota mais recente", dedupeBook.notes.map(\.text), ["nova"])

var emptyBook = Book(title: "Y", fileName: "y.pdf", path: "/tmp/y.pdf", totalPages: 0)
emptyBook.lastPage = 5
emptyBook.studiedPages = [1, 1, -2]
emptyBook.notes = [PageNote(page: 1, text: "não apagar")]
emptyBook.bookmarks = [BookmarkItem(page: 1, label: "não apagar")]
StudyLogic.clampBook(&emptyBook)
checkEqual("clamp total desconhecido preserva posição", emptyBook.lastPage, 5)
checkEqual("clamp total desconhecido preserva estudadas", emptyBook.studiedPages, [1])
checkEqual("clamp total desconhecido preserva notas", emptyBook.notes.map(\.text), ["não apagar"])
checkEqual("clamp total desconhecido preserva marcadores", emptyBook.bookmarks.map(\.label), ["não apagar"])

// Regressão: página extrema com total corrompido não pode estourar em
// `page + 1` (UI) nem em readingProgress.
var extremeBook = Book(title: "Z", fileName: "z.pdf", path: "/tmp/z.pdf", totalPages: 0)
extremeBook.lastPage = Int.max
extremeBook.furthestPage = Int.max
extremeBook.exercisesDone = Int.max
extremeBook.studiedPages = [Int.max, 3]
extremeBook.notes = [PageNote(page: Int.max, text: "absurda"), PageNote(page: 2, text: "boa")]
extremeBook.bookmarks = [BookmarkItem(page: Int.max, label: "absurdo")]
StudyLogic.clampBook(&extremeBook)
checkEqual("clamp extremo limita posição", extremeBook.lastPage, StudyLogic.maximumPageIndex)
checkEqual("clamp extremo limita furthest", extremeBook.furthestPage, StudyLogic.maximumPageIndex)
checkEqual("clamp extremo limita exercícios", extremeBook.exercisesDone, 1_000_000)
checkEqual("clamp extremo descarta estudada absurda", extremeBook.studiedPages, [3])
checkEqual("clamp extremo descarta nota absurda", extremeBook.notes.map(\.text), ["boa"])
check("clamp extremo descarta marcador absurdo", extremeBook.bookmarks.isEmpty)
var rawExtreme = Book(title: "Z", fileName: "z.pdf", path: "/tmp/z.pdf", totalPages: 10)
rawExtreme.furthestPage = Int.max
checkClose("readingProgress extremo não estoura", rawExtreme.readingProgress, 1)
let extremeActivity = StudyLogic.sanitized(LibraryData(
    flashcards: [Flashcard(front: "f", back: "b", page: Int.max)],
    activity: ["2026-12-16": DayActivity(pages: Int.max, minutes: Int.max, reviews: Int.max)]
))
checkEqual("sanitiza atividade extrema", extremeActivity.activity["2026-12-16"]?.pages, 1_000_000)
check("sanitiza página absurda do cartão", extremeActivity.flashcards.first?.page == nil)
if let decodedBookmark = decodeLibrary(
    #"{"books":[{"title":"X","fileName":"x.pdf","path":"/tmp/x.pdf","totalPages":5,"bookmarks":[{"page":9223372036854775807}]}]}"#
) {
    check("decode marcador página extrema sem label não estoura",
          decodedBookmark.books.first?.bookmarks.first != nil)
} else {
    check("decode marcador página extrema sem label não estoura", false)
}

let dirty = LibraryData(
    books: [clampBook],
    flashcards: [Flashcard(front: "f", back: "b", page: -3,
                           intervalDays: -2, easeFactor: 0.5,
                           repetitions: -1, lapses: -4)],
    activity: ["2026-12-16": DayActivity(pages: -1, minutes: -5, reviews: -2,
                                         visited: ["a", "a", "b"])],
    settings: AppSettings(dailyPageGoal: 0, dailyMinuteGoal: 9999,
                          focusMinutes: 0, breakMinutes: 999)
)
let clean = StudyLogic.sanitized(dirty)
checkEqual("sanitiza settings página", clean.settings.dailyPageGoal, 1)
checkEqual("sanitiza settings minutos", clean.settings.dailyMinuteGoal, 600)
checkEqual("sanitiza settings foco", clean.settings.focusMinutes, 5)
checkEqual("sanitiza settings pausa", clean.settings.breakMinutes, 60)
checkEqual("sanitiza limiar de ociosidade no piso",
           StudyLogic.sanitizedSettings(AppSettings(idleThresholdSeconds: 0)).idleThresholdSeconds, 30)
checkEqual("sanitiza limiar de ociosidade no teto",
           StudyLogic.sanitizedSettings(AppSettings(idleThresholdSeconds: 999_999)).idleThresholdSeconds, 3600)
checkEqual("sanitiza limiar válido não muda",
           StudyLogic.sanitizedSettings(AppSettings(idleThresholdSeconds: 300)).idleThresholdSeconds, 300)
check("sanitiza preserva atividade desligada",
      !StudyLogic.sanitizedSettings(AppSettings(requireActivityForMinutes: false)).requireActivityForMinutes)
checkEqual("sanitiza atividade negativa", clean.activity["2026-12-16"]?.pages, 0)
checkEqual("sanitiza reviews negativas", clean.activity["2026-12-16"]?.reviews, 0)
checkEqual("sanitiza visited duplicado", clean.activity["2026-12-16"]?.visited, ["a", "b"])
checkClose("sanitiza ease mínima", clean.flashcards.first?.easeFactor ?? 0, 1.3)
checkEqual("sanitiza intervalo negativo", clean.flashcards.first?.intervalDays, 0)
check("sanitiza página negativa do cartão", clean.flashcards.first?.page == nil)

let extreme = StudyLogic.sanitized(LibraryData(flashcards: [
    Flashcard(front: "f", back: "b", intervalDays: Int.max,
              easeFactor: .nan, repetitions: Int.max, lapses: Int.max)
]))
checkEqual("sanitiza intervalo gigante tem teto", extreme.flashcards.first?.intervalDays, 3650)
checkClose("sanitiza ease NaN vira padrão", extreme.flashcards.first?.easeFactor ?? 0, 2.5)
checkEqual("sanitiza repetições gigantes têm teto", extreme.flashcards.first?.repetitions, 100_000)

var dupBook = Book(title: "Dup", fileName: "d.pdf", path: "/tmp/d.pdf", totalPages: 10)
let dupCard = Flashcard(front: "f", back: "b")
let deduped = StudyLogic.sanitized(LibraryData(books: [dupBook, dupBook],
                                               flashcards: [dupCard, dupCard]))
checkEqual("sanitiza ids de livro duplicados", deduped.books.count, 1)
checkEqual("sanitiza ids de cartão duplicados", deduped.flashcards.count, 1)

// MARK: - Pomodoro (decisões puras)

checkEqual("crédito pomodoro 30s decorridos", StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25, remainingSeconds: 24 * 60 + 30), 0)
checkEqual("crédito pomodoro 10min decorridos", StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25, remainingSeconds: 15 * 60), 10)
checkEqual("crédito pomodoro sessão cheia", StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25, remainingSeconds: 0), 25)
check("configure reinicia se não começou",
      StudyLogic.pomodoroShouldResetOnConfigure(isRunning: false, remainingSeconds: 1500, oldFullSeconds: 1500))
check("configure preserva se pausado no meio",
      !StudyLogic.pomodoroShouldResetOnConfigure(isRunning: false, remainingSeconds: 900, oldFullSeconds: 1500))
check("configure preserva se rodando",
      !StudyLogic.pomodoroShouldResetOnConfigure(isRunning: true, remainingSeconds: 1500, oldFullSeconds: 1500))

// MARK: - Normalização de texto selecionado

checkEqual("normaliza hifenização",
           StudyLogic.normalizeSelectedText("A infor-\nmação é importante."),
           "A informação é importante.")
checkEqual("normaliza quebras e espaços",
           StudyLogic.normalizeSelectedText("  linha um\n\n  linha   dois  "),
           "linha um linha dois")
checkEqual("não junta hífen antes de maiúscula",
           StudyLogic.normalizeSelectedText("bem-\nVindo"),
           "bem- Vindo")
checkEqual("normaliza vazio", StudyLogic.normalizeSelectedText(" \n "), "")

// MARK: - Revisão espaçada

let now = date(2026, 12, 16, 15)
func scheduled(_ card: Flashcard, _ grade: ReviewGrade) -> Flashcard {
    SpacedRepetition.schedule(card: card, grade: grade, now: now, calendar: utcCalendar)
}
func dueKey(_ card: Flashcard) -> String {
    DayKey.string(for: card.dueDate, calendar: utcCalendar)
}

let newCard = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)

// Bom: 1d, 3d, ×ease
let good1 = scheduled(newCard, .good)
checkEqual("Bom cartão novo = 1 dia", good1.intervalDays, 1)
checkEqual("Bom cartão novo vence amanhã", dueKey(good1), "2026-12-17")
checkEqual("Bom conta repetição", good1.repetitions, 1)
checkClose("Bom mantém ease", good1.easeFactor, 2.5)
let good2 = scheduled(good1, .good)
checkEqual("Bom segunda vez = 3 dias", good2.intervalDays, 3)
let good3 = scheduled(good2, .good)
checkEqual("Bom terceira vez = 3×2,5 arredondado", good3.intervalDays, 8)
let good4 = scheduled(good3, .good)
checkEqual("Bom quarta vez = 8×2,5", good4.intervalDays, 20)

// Difícil: 1d, ×1,2, ease -0,15
let hard1 = scheduled(newCard, .hard)
checkEqual("Difícil cartão novo = 1 dia", hard1.intervalDays, 1)
checkClose("Difícil ease -0,15", hard1.easeFactor, 2.35)
let hard2 = scheduled(Flashcard(front: "f", back: "b", intervalDays: 10,
                                easeFactor: 2.5, repetitions: 3), .hard)
checkEqual("Difícil intervalo ×1,2", hard2.intervalDays, 12)
let hardFloor = scheduled(Flashcard(front: "f", back: "b", intervalDays: 5,
                                    easeFactor: 1.35, repetitions: 2), .hard)
checkClose("Difícil respeita ease mínima", hardFloor.easeFactor, 1.3)

// Fácil: 4d, 7d, ×ease×1,3, ease +0,15
let easy1 = scheduled(newCard, .easy)
checkEqual("Fácil cartão novo = 4 dias", easy1.intervalDays, 4)
checkClose("Fácil ease +0,15", easy1.easeFactor, 2.65)
let easy2 = scheduled(easy1, .easy)
checkEqual("Fácil segunda vez = 7 dias", easy2.intervalDays, 7)
let easy3 = scheduled(Flashcard(front: "f", back: "b", intervalDays: 10,
                                easeFactor: 2.5, repetitions: 3), .easy)
checkEqual("Fácil intervalo ×ease×1,3", easy3.intervalDays, 33)
let easyCap = scheduled(Flashcard(front: "f", back: "b", intervalDays: 10,
                                  easeFactor: 2.95, repetitions: 3), .easy)
checkClose("Fácil respeita ease máxima", easyCap.easeFactor, 3.0)

// De novo (original): intervalo 0, vence agora e repete na sessão; zera repetições, ease -0,20, lapso só se aprendido
let againNew = scheduled(newCard, .again)
checkEqual("De novo cartão novo intervalo 0", againNew.intervalDays, 0)
checkEqual("De novo cartão novo sem lapso", againNew.lapses, 0)
checkClose("De novo ease -0,20", againNew.easeFactor, 2.3)
checkEqual("De novo cartão novo vence agora", againNew.dueDate, now)
checkEqual("De novo botão mostra agora", SpacedRepetition.intervalLabel(days: SpacedRepetition.previewIntervalDays(card: newCard, grade: .again)), "agora")
let learned = Flashcard(front: "f", back: "b", intervalDays: 20,
                        easeFactor: 2.5, repetitions: 4, lapses: 1)
let againLearned = scheduled(learned, .again)
checkEqual("De novo zera repetições", againLearned.repetitions, 0)
checkEqual("De novo 20 dias volta para 0", againLearned.intervalDays, 0)
checkEqual("De novo aprendido vence agora", againLearned.dueDate, now)
checkEqual("De novo conta lapso", againLearned.lapses, 2)
let lapseByInterval = scheduled(Flashcard(front: "f", back: "b", intervalDays: 5,
                                          repetitions: 0, lapses: 0), .again)
checkEqual("De novo conta lapso por intervalo mesmo sem repetições", lapseByInterval.lapses, 1)
let relearned = scheduled(againLearned, .good)
checkEqual("Depois de De novo, Bom recomeça em 1 dia", relearned.intervalDays, 1)
let againFloor = scheduled(Flashcard(front: "f", back: "b", intervalDays: 5,
                                     easeFactor: 1.4, repetitions: 2), .again)
checkClose("De novo respeita ease mínima", againFloor.easeFactor, 1.3)

// Preview bate com o agendamento
for grade in ReviewGrade.allCases {
    checkEqual("preview \(grade.label) bate com schedule",
               SpacedRepetition.previewIntervalDays(card: learned, grade: grade),
               scheduled(learned, grade).intervalDays)
}
checkEqual("rótulo intervalo agora", SpacedRepetition.intervalLabel(days: 0), "agora")
checkEqual("rótulo intervalo 1 dia", SpacedRepetition.intervalLabel(days: 1), "1 dia")
checkEqual("rótulo intervalo dias", SpacedRepetition.intervalLabel(days: 7), "7 dias")

// Fila de vencidos
let dueYesterday = Flashcard(front: "ontem", back: "b", createdAt: date(2026, 12, 1),
                             dueDate: date(2026, 12, 15, 23))
let dueTodayLate = Flashcard(front: "hoje", back: "b", createdAt: date(2026, 12, 2),
                             dueDate: date(2026, 12, 16, 23))
let dueTomorrow = Flashcard(front: "amanhã", back: "b", createdAt: date(2026, 12, 3),
                            dueDate: date(2026, 12, 17, 0))
let queue = SpacedRepetition.dueCards([dueTomorrow, dueTodayLate, dueYesterday],
                                      now: now, calendar: utcCalendar)
checkEqual("fila só vencidos até hoje, ordenada", queue.map(\.front), ["ontem", "hoje"])
check("vencido hoje à noite conta como vencido",
      SpacedRepetition.isDue(dueTodayLate, now: now, calendar: utcCalendar))
check("vencimento amanhã não conta",
      !SpacedRepetition.isDue(dueTomorrow, now: now, calendar: utcCalendar))

// MARK: - Ampliação: agendador em sequências longas e invariantes

func calendar(offsetHours: Int) -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: offsetHours * 3600)!
    return cal
}

// 30x Bom seguidos, avançando o relógio até o vencimento de cada vez.
var simCard = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)
var simNow = now
var simIntervals: [Int] = []
var simViolations = 0
for _ in 0..<30 {
    simCard = SpacedRepetition.schedule(card: simCard, grade: .good,
                                        now: simNow, calendar: utcCalendar)
    simIntervals.append(simCard.intervalDays)
    if simCard.intervalDays < 1 || simCard.intervalDays > 3650 { simViolations += 1 }
    if simCard.easeFactor < 1.3 || simCard.easeFactor > 3.0 { simViolations += 1 }
    if simCard.dueDate <= utcCalendar.startOfDay(for: simNow) { simViolations += 1 }
    simNow = simCard.dueDate
}
checkEqual("30x Bom: primeiros intervalos 1,3,8,20,50",
           Array(simIntervals.prefix(5)), [1, 3, 8, 20, 50])
check("30x Bom: intervalos nunca diminuem",
      zip(simIntervals, simIntervals.dropFirst()).allSatisfy { $0 <= $1 })
checkEqual("30x Bom: intervalo final bate no teto de 3650 dias",
           simIntervals.last, 3650)
checkEqual("30x Bom: repetições acumulam", simCard.repetitions, 30)
checkClose("30x Bom: ease intacta", simCard.easeFactor, 2.5)
checkEqual("30x Bom: nenhuma invariante quebrada", simViolations, 0)

// Padrão misto repetido 6 vezes (30 revisões com lapso em cada ciclo).
var mixed = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)
var mixedViolations = 0
for _ in 0..<6 {
    for grade in [ReviewGrade.good, .good, .hard, .easy, .again] {
        let before = mixed
        mixed = SpacedRepetition.schedule(card: mixed, grade: grade,
                                          now: now, calendar: utcCalendar)
        if grade == .again {
            if mixed.intervalDays != 0 || mixed.dueDate != now {
                mixedViolations += 1
            }
        } else if mixed.intervalDays < 1 || mixed.dueDate <= now {
            mixedViolations += 1
        }
        if mixed.easeFactor < 1.3 || mixed.easeFactor > 3.0 { mixedViolations += 1 }
        if mixed.lapses < before.lapses { mixedViolations += 1 }
    }
}
checkEqual("padrão misto 30 revisões: lapsos por ciclo", mixed.lapses, 6)
checkEqual("padrão misto zera repetições no De novo", mixed.repetitions, 0)
checkEqual("padrão misto: nenhuma invariante quebrada", mixedViolations, 0)
checkClose("padrão misto: ease desce até o piso", mixed.easeFactor, 1.3)

// Difícil repetido: intervalo cresce devagar, ease bate no piso.
var hardSim = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)
var hardIntervals: [Int] = []
for _ in 0..<20 {
    hardSim = SpacedRepetition.schedule(card: hardSim, grade: .hard,
                                        now: now, calendar: utcCalendar)
    hardIntervals.append(hardSim.intervalDays)
}
checkEqual("20x Difícil: primeiros intervalos crescem", Array(hardIntervals.prefix(4)), [1, 2, 3, 4])
check("20x Difícil: intervalo final maior que o inicial",
      (hardIntervals.last ?? 0) > 1)
checkClose("20x Difícil: ease no piso", hardSim.easeFactor, 1.3)
checkEqual("20x Difícil: repetições", hardSim.repetitions, 20)

// Fácil repetido: ease bate no teto e intervalo no teto.
var easySim = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)
for _ in 0..<15 {
    easySim = SpacedRepetition.schedule(card: easySim, grade: .easy,
                                        now: now, calendar: utcCalendar)
}
checkClose("15x Fácil: ease no teto", easySim.easeFactor, 3.0)
checkEqual("15x Fácil: intervalo no teto", easySim.intervalDays, 3650)
checkEqual("15x Fácil: repetições", easySim.repetitions, 15)

// De novo repetido em cartão novo: nunca conta lapso, sempre repete na sessão.
var againSim = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)
for _ in 0..<10 {
    againSim = SpacedRepetition.schedule(card: againSim, grade: .again,
                                         now: now, calendar: utcCalendar)
}
checkEqual("10x De novo em cartão novo: sem lapsos", againSim.lapses, 0)
checkEqual("10x De novo: intervalo sempre 0", againSim.intervalDays, 0)
checkClose("10x De novo: ease no piso", againSim.easeFactor, 1.3)
checkEqual("10x De novo: vence agora", againSim.dueDate, now)

// Cartão maduro que falha: intervalo 0, repete na sessão e reaprende do zero.
var mature = Flashcard(front: "f", back: "b", intervalDays: 180,
                       easeFactor: 2.6, repetitions: 8, lapses: 0)
mature = scheduled(mature, .again)
checkEqual("maduro De novo: lapso", mature.lapses, 1)
checkEqual("maduro De novo: 180 volta para 0", mature.intervalDays, 0)
checkEqual("maduro De novo: vence agora", mature.dueDate, now)
checkEqual("maduro De novo: repetições zeradas", mature.repetitions, 0)
mature = scheduled(mature, .good)
checkEqual("maduro reaprendendo: Bom = 1 dia", mature.intervalDays, 1)
mature = scheduled(mature, .good)
checkEqual("maduro reaprendendo: Bom = 3 dias", mature.intervalDays, 3)
checkEqual("maduro reaprendendo: lapso preservado", mature.lapses, 1)

// Matriz de estados x notas: preview = schedule e invariantes sempre valem.
let cardStates: [(String, Flashcard)] = [
    ("novo", Flashcard(front: "f", back: "b")),
    ("rep1", Flashcard(front: "f", back: "b", intervalDays: 1, repetitions: 1)),
    ("rep2", Flashcard(front: "f", back: "b", intervalDays: 3, repetitions: 2)),
    ("maduro ease mínima", Flashcard(front: "f", back: "b", intervalDays: 100,
                                     easeFactor: 1.3, repetitions: 9)),
    ("maduro ease máxima", Flashcard(front: "f", back: "b", intervalDays: 100,
                                     easeFactor: 3.0, repetitions: 9)),
    ("rep sem intervalo", Flashcard(front: "f", back: "b", intervalDays: 0,
                                    repetitions: 5)),
    ("intervalo no teto", Flashcard(front: "f", back: "b", intervalDays: 3650,
                                    repetitions: 12)),
    ("corrompido", Flashcard(front: "f", back: "b", intervalDays: Int.max,
                             easeFactor: .nan, repetitions: Int.max, lapses: -3)),
    ("negativo", Flashcard(front: "f", back: "b", intervalDays: -10,
                           easeFactor: -1, repetitions: -2, lapses: -1)),
]
for (stateName, stateCard) in cardStates {
    for grade in ReviewGrade.allCases {
        let result = scheduled(stateCard, grade)
        let preview = SpacedRepetition.previewIntervalDays(card: stateCard, grade: grade)
        var ok = preview == result.intervalDays
            && result.easeFactor >= 1.3 && result.easeFactor <= 3.0
            && result.repetitions >= 0 && result.repetitions <= 100_000
            && result.lapses >= 0
        if grade == .again {
            ok = ok && result.intervalDays == 0 && result.dueDate == now
                && result.repetitions == 0
        } else {
            ok = ok && result.intervalDays >= 1 && result.intervalDays <= 3650
                && result.dueDate > utcCalendar.startOfDay(for: now)
        }
        check("invariantes \(stateName) + \(grade.label)", ok)
    }
}
checkEqual("rótulo intervalo negativo vira agora",
           SpacedRepetition.intervalLabel(days: -5), "agora")
checkEqual("dueDate intervalo negativo é hoje",
           DayKey.string(for: SpacedRepetition.dueDate(intervalDays: -3, now: now,
                                                       calendar: utcCalendar),
                         calendar: utcCalendar),
           "2026-12-16")
checkEqual("dueDate intervalo gigante tem teto",
           SpacedRepetition.dueDate(intervalDays: Int.max, now: now, calendar: utcCalendar),
           SpacedRepetition.dueDate(intervalDays: 3650, now: now, calendar: utcCalendar))

// Fila de vencidos: desempates e bordas.
let tieA = Flashcard(front: "A", back: "b", createdAt: date(2026, 12, 5),
                     dueDate: date(2026, 12, 16, 0))
let tieB = Flashcard(front: "B", back: "b", createdAt: date(2026, 12, 1),
                     dueDate: date(2026, 12, 16, 0))
checkEqual("fila desempata pela criação",
           SpacedRepetition.dueCards([tieA, tieB], now: now,
                                     calendar: utcCalendar).map(\.front),
           ["B", "A"])
checkEqual("fila vazia sem cartões",
           SpacedRepetition.dueCards([], now: now, calendar: utcCalendar).count, 0)
checkEqual("fila vazia só com futuros",
           SpacedRepetition.dueCards([dueTomorrow], now: now,
                                     calendar: utcCalendar).count, 0)
check("vencimento exatamente à meia-noite de amanhã não é hoje",
      !SpacedRepetition.isDue(
        Flashcard(front: "f", back: "b", dueDate: date(2026, 12, 17, 0)),
        now: now, calendar: utcCalendar))
check("vencimento à meia-noite de hoje já venceu",
      SpacedRepetition.isDue(
        Flashcard(front: "f", back: "b", dueDate: date(2026, 12, 16, 0)),
        now: date(2026, 12, 16, 0), calendar: utcCalendar))

// MARK: - Ampliação: decode tolerante / fuzz leve

check("JSON truncado não decodifica", decodeLibrary("{\"books\": [") == nil)
check("JSON vazio não decodifica", decodeLibrary("") == nil)
check("JSON array na raiz não decodifica", decodeLibrary("[]") == nil)
check("JSON null na raiz não decodifica", decodeLibrary("null") == nil)
check("JSON texto na raiz não decodifica", decodeLibrary("\"oi\"") == nil)

if let only = decodeLibrary("{\"books\": \"não é array\", \"flashcards\": [{\"front\": \"p\", \"back\": \"r\"}]}") {
    checkEqual("books com tipo errado vira vazio", only.books.count, 0)
    checkEqual("flashcards sobrevivem a books errado", only.flashcards.count, 1)
} else { check("books com tipo errado não derruba o resto", false) }

if let only = decodeLibrary("{\"flashcards\": 42, \"books\": [{\"title\": \"Livro\", \"totalPages\": 10}]}") {
    checkEqual("flashcards com tipo errado vira vazio", only.flashcards.count, 0)
    checkEqual("livro sobrevive a flashcards errado", only.books.first?.title, "Livro")
} else { check("flashcards com tipo errado não derruba o resto", false) }

if let only = decodeLibrary("{\"activity\": [1,2], \"settings\": \"x\", \"schemaVersion\": \"dois\"}") {
    checkEqual("activity com tipo errado vira vazia", only.activity.count, 0)
    checkEqual("settings com tipo errado vira padrão", only.settings.dailyPageGoal, 10)
    checkEqual("schemaVersion com tipo errado vira 1", only.schemaVersion, 1)
} else { check("activity/settings errados não derrubam", false) }

if let mixedActivity = decodeLibrary("""
{"activity": {
  "2026-12-16": {"pages": 3, "minutes": "muito", "reviews": 2, "visited": [1, "a"]},
  "2026-12-15": 42,
  "2026-12-14": {"pages": 1}
}}
""") {
    checkEqual("dia escalar é descartado, os outros ficam",
               mixedActivity.activity.count, 2)
    checkEqual("campo errado do dia vira 0, resto fica",
               mixedActivity.activity["2026-12-16"]?.pages, 3)
    checkEqual("minutes com tipo errado vira 0",
               mixedActivity.activity["2026-12-16"]?.minutes, 0)
    checkEqual("visited com tipo errado vira vazio",
               mixedActivity.activity["2026-12-16"]?.visited, [])
} else { check("activity mista decodifica", false) }

if let badFields = decodeLibrary("""
{"books": [{
  "id": "não-é-uuid", "title": 7, "fileName": null, "path": ["/tmp"],
  "bookmarkData": "!!!não-base64!!!", "totalPages": 10.5, "lastPage": "3",
  "furthestPage": true, "studiedPages": [0, "um", 2], "exercisesDone": -4,
  "bookmarks": "nenhum", "notes": null,
  "addedAt": "ontem", "lastOpenedAt": "nunca"
}],
 "flashcards": [{
  "id": 1, "bookID": "xyz", "front": "p", "back": null, "page": "dois",
  "createdAt": "2026-13-45T99:99:99Z", "dueDate": 123,
  "intervalDays": "3", "easeFactor": "alto", "repetitions": 2.7, "lapses": -1
 }],
 "settings": {"dailyPageGoal": "10", "dailyMinuteGoal": 45,
              "focusMinutes": null, "breakMinutes": 7}}
""") {
    let book = badFields.books.first
    check("livro com todos os campos errados sobrevive", book != nil)
    checkEqual("title errado vira Sem título", book?.title, "Sem título")
    checkEqual("totalPages fracionário vira 0", book?.totalPages, 0)
    checkEqual("studiedPages com elemento errado vira vazio", book?.studiedPages, [])
    check("bookmarkData inválido vira nil", book?.bookmarkData == nil)
    check("lastOpenedAt inválido vira nil", book?.lastOpenedAt == nil)
    let card = badFields.flashcards.first
    check("flashcard com campos errados sobrevive", card != nil)
    check("bookID inválido vira nil", card?.bookID == nil)
    check("page com tipo errado vira nil", card?.page == nil)
    checkEqual("back null vira vazio", card?.back, "")
    checkClose("easeFactor com tipo errado vira padrão", card?.easeFactor ?? 0, 2.5)
    checkEqual("repetitions fracionário vira 0", card?.repetitions, 0)
    checkEqual("settings campo errado vira padrão, certo fica",
               [badFields.settings.dailyPageGoal, badFields.settings.dailyMinuteGoal,
                badFields.settings.focusMinutes, badFields.settings.breakMinutes],
               [10, 45, 25, 7])
} else { check("campos errados em tudo decodifica", false) }

if let extremeJSON = decodeLibrary("""
{"books": [{"title": "Grande", "totalPages": 9223372036854775807,
            "lastPage": -9223372036854775807,
            "studiedPages": [0, 9223372036854775807]}],
 "flashcards": [{"front": "p", "back": "r", "intervalDays": 9223372036854775807,
                 "easeFactor": 1e308, "repetitions": 9223372036854775807}]}
""") {
    let cleaned = StudyLogic.sanitized(extremeJSON)
    checkEqual("JSON extremo: intervalo saneado tem teto",
               cleaned.flashcards.first?.intervalDays, 3650)
    checkClose("JSON extremo: ease gigante saneada tem teto",
               cleaned.flashcards.first?.easeFactor ?? 0, 3.0)
    checkEqual("JSON extremo: lastPage negativo saneado",
               cleaned.books.first?.lastPage, 0)
    checkClose("JSON extremo: progresso continua em 0...1",
               cleaned.books.first?.readingProgress ?? -1, 0)
} else { check("JSON com números extremos decodifica", false) }

// IDs duplicados vindos do JSON: sanitização mantém o primeiro.
let dupID = "22222222-2222-2222-2222-222222222222"
if let dupJSON = decodeLibrary("""
{"books": [
   {"id": "\(dupID)", "title": "Primeiro", "totalPages": 10},
   {"id": "\(dupID)", "title": "Segundo", "totalPages": 20}],
 "flashcards": [
   {"id": "\(dupID)", "front": "primeiro", "back": "r"},
   {"id": "\(dupID)", "front": "segundo", "back": "r"}]}
""") {
    let cleaned = StudyLogic.sanitized(dupJSON)
    checkEqual("JSON ids duplicados: fica o primeiro livro",
               cleaned.books.map(\.title), ["Primeiro"])
    checkEqual("JSON ids duplicados: fica o primeiro cartão",
               cleaned.flashcards.map(\.front), ["primeiro"])
} else { check("JSON com ids duplicados decodifica", false) }

// Campos desconhecidos (versão futura) são ignorados.
if let future = decodeLibrary("""
{"schemaVersion": 99, "campoNovo": {"x": 1},
 "books": [{"title": "Futuro", "totalPages": 5, "corDaCapa": "azul"}]}
""") {
    checkEqual("JSON de versão futura decodifica", future.books.first?.title, "Futuro")
    checkEqual("schema futuro é preservado na sanitização",
               StudyLogic.sanitized(future).schemaVersion, 99)
} else { check("JSON de versão futura decodifica", false) }

// MARK: - Ampliação: DayKey, streak e poda nas bordas

checkEqual("DayKey fuso +14 já é amanhã",
           DayKey.string(for: date(2026, 1, 1, 12), calendar: calendar(offsetHours: 14)),
           "2026-01-02")
checkEqual("DayKey fuso -12 ainda é ontem",
           DayKey.string(for: date(2026, 1, 1, 12), calendar: calendar(offsetHours: -12)),
           "2026-01-01")
checkEqual("DayKey meia-noite exata",
           DayKey.string(for: date(2026, 2, 28, 0), calendar: utcCalendar),
           "2026-02-28")
checkEqual("streak atravessa virada de ano", StudyLogic.streak(activity: [
    "2027-01-01": DayActivity(pages: 1),
    "2026-12-31": DayActivity(pages: 1),
    "2026-12-30": DayActivity(pages: 1),
], today: date(2027, 1, 1), calendar: utcCalendar), 3)
checkEqual("streak em fevereiro bissexto", StudyLogic.streak(activity: [
    "2024-03-01": DayActivity(pages: 1),
    "2024-02-29": DayActivity(pages: 1),
    "2024-02-28": DayActivity(pages: 1),
], today: date(2024, 3, 1), calendar: utcCalendar), 3)
checkEqual("streak fevereiro não bissexto", StudyLogic.streak(activity: [
    "2026-03-01": DayActivity(pages: 1),
    "2026-02-28": DayActivity(pages: 1),
    "2026-02-27": DayActivity(pages: 1),
], today: date(2026, 3, 1), calendar: utcCalendar), 3)

// 30 dias seguidos gerados, com buraco no dia 15 a partir de hoje.
var streak450Activity: [String: DayActivity] = [:]
for offset in 0..<30 where offset != 15 {
    let day = utcCalendar.date(byAdding: .day, value: -offset, to: today)!
    streak450Activity[DayKey.string(for: day, calendar: utcCalendar)] =
        DayActivity(pages: 1)
}
checkEqual("streak longo para no buraco de 1 dia",
           StudyLogic.streak(activity: streak450Activity, today: today,
                             calendar: utcCalendar), 15)
streak450Activity[DayKey.string(for: utcCalendar.date(byAdding: .day, value: -15,
                                                 to: today)!,
                           calendar: utcCalendar)] = DayActivity(reviews: 1)
checkEqual("streak longo completo de 30 dias",
           StudyLogic.streak(activity: streak450Activity, today: today,
                             calendar: utcCalendar), 30)
checkEqual("atividade futura não estica o streak", streak([
    "2026-12-17": DayActivity(pages: 1),
    "2026-12-16": DayActivity(pages: 1),
]), 1)
checkEqual("chave de dia inválida é ignorada", streak([
    "não-é-data": DayActivity(pages: 9),
    "2026-12-16": DayActivity(pages: 1),
]), 1)
check("hasActivity nil é falso", !StudyLogic.hasActivity(nil))
check("hasActivity zerado é falso", !StudyLogic.hasActivity(DayActivity()))
check("hasActivity só visited é falso",
      !StudyLogic.hasActivity(DayActivity(visited: ["a:1"])))
check("hasActivity negativo é falso",
      !StudyLogic.hasActivity(DayActivity(pages: -1, minutes: -1, reviews: -1)))
check("hasActivity minutos conta", StudyLogic.hasActivity(DayActivity(minutes: 1)))

// Poda na fronteira exata da retenção (400 dias: corte em 2025-11-11).
let boundaryPruned = StudyLogic.prunedActivity([
    "2025-11-10": DayActivity(pages: 1),
    "2025-11-11": DayActivity(pages: 1),
    "2025-11-12": DayActivity(pages: 1),
    "2026-12-16": DayActivity(pages: 1),
], today: today, calendar: utcCalendar, retentionDays: 400)
checkEqual("poda mantém o dia exato do corte",
           boundaryPruned.keys.sorted(),
           ["2025-11-11", "2025-11-12", "2026-12-16"])
let zeroRetention = StudyLogic.prunedActivity([
    "2026-12-15": DayActivity(pages: 1),
    "2026-12-16": DayActivity(pages: 1),
    "2026-12-17": DayActivity(pages: 1),
], today: today, calendar: utcCalendar, retentionDays: 0)
checkEqual("poda retenção 0 mantém hoje e futuro",
           zeroRetention.keys.sorted(), ["2026-12-16", "2026-12-17"])
checkEqual("poda de dicionário vazio",
           StudyLogic.prunedActivity([:], today: today,
                                     calendar: utcCalendar).count, 0)

// MARK: - Ampliação: progresso, clamp e sanitização nas bordas

check("página válida primeira", StudyLogic.isValidPage(totalPages: 10, page: 0))
check("página válida última", StudyLogic.isValidPage(totalPages: 10, page: 9))
check("página igual ao total é inválida",
      !StudyLogic.isValidPage(totalPages: 10, page: 10))
check("página negativa é inválida",
      !StudyLogic.isValidPage(totalPages: 10, page: -1))
check("livro sem páginas não tem página válida",
      !StudyLogic.isValidPage(totalPages: 0, page: 0))
check("total negativo não tem página válida",
      !StudyLogic.isValidPage(totalPages: -5, page: 0))
checkClose("progresso 0 de 10", StudyLogic.progress(numerator: 0, denominator: 10), 0)
checkClose("progresso 10 de 10", StudyLogic.progress(numerator: 10, denominator: 10), 1)
checkClose("progresso denominador negativo",
           StudyLogic.progress(numerator: 5, denominator: -10), 0)
checkClose("progresso numerador gigante",
           StudyLogic.progress(numerator: Int.max, denominator: 3), 1)

var onePage = Book(title: "Um", fileName: "um.pdf", path: "/tmp/um.pdf", totalPages: 1)
onePage.lastPage = 7
onePage.furthestPage = 7
onePage.studiedPages = [0, 0, 1]
StudyLogic.clampBook(&onePage)
checkEqual("livro de 1 página: posição clampada", onePage.lastPage, 0)
checkEqual("livro de 1 página: estudada além do fim preservada", onePage.studiedPages, [0, 1])
checkEqual("livro de 1 página: contagem visível", onePage.visibleStudiedCount, 1)
checkClose("livro de 1 página estudada: 100%", onePage.studiedProgress, 1)
check("isStudied página estudada", onePage.isStudied(0))
check("isStudied página além do fim segue guardada", onePage.isStudied(1))

var negativeTotal = Book(title: "Neg", fileName: "n.pdf", path: "/tmp/n.pdf",
                         totalPages: -5)
negativeTotal.notes = [PageNote(page: 3, text: "preservar")]
negativeTotal.studiedPages = [3, 3, -1]
StudyLogic.clampBook(&negativeTotal)
checkEqual("total negativo preserva notas", negativeTotal.notes.map(\.text),
           ["preservar"])
checkEqual("total negativo limpa estudadas inválidas",
           negativeTotal.studiedPages, [3])
checkClose("total negativo progresso zero", negativeTotal.studiedProgress, 0)

var sortBook = Book(title: "S", fileName: "s.pdf", path: "/tmp/s.pdf", totalPages: 20)
sortBook.bookmarks = [BookmarkItem(page: 9, label: "nove"),
                      BookmarkItem(page: 2, label: "dois A",
                                   createdAt: Date(timeIntervalSince1970: 1_000)),
                      BookmarkItem(page: 2, label: "dois B",
                                   createdAt: Date(timeIntervalSince1970: 2_000)),
                      BookmarkItem(page: 5, label: "cinco")]
sortBook.notes = [PageNote(page: 8, text: "oito"),
                  PageNote(page: 1, text: "um A",
                           updatedAt: Date(timeIntervalSince1970: 1_000)),
                  PageNote(page: 1, text: "um B",
                           updatedAt: Date(timeIntervalSince1970: 2_000))]
StudyLogic.clampBook(&sortBook)
checkEqual("marcadores ordenados e dedupe mantém o primeiro",
           sortBook.bookmarks.map(\.label), ["dois A", "cinco", "nove"])
checkEqual("notas ordenadas e dedupe mantém a mais recente",
           sortBook.notes.map(\.text), ["um B", "oito"])

let settingsInRange = AppSettings(dailyPageGoal: 200, dailyMinuteGoal: 600,
                                  focusMinutes: 120, breakMinutes: 60)
checkEqual("settings no teto exato não mudam",
           StudyLogic.sanitizedSettings(settingsInRange), settingsInRange)
let settingsFloor = AppSettings(dailyPageGoal: 1, dailyMinuteGoal: 5,
                                focusMinutes: 5, breakMinutes: 1)
checkEqual("settings no piso exato não mudam",
           StudyLogic.sanitizedSettings(settingsFloor), settingsFloor)
checkEqual("settings absurdas dos dois lados", StudyLogic.sanitizedSettings(
    AppSettings(dailyPageGoal: Int.max, dailyMinuteGoal: Int.min,
                focusMinutes: -25, breakMinutes: 10_000)),
    AppSettings(dailyPageGoal: 200, dailyMinuteGoal: 5,
                focusMinutes: 5, breakMinutes: 60))

checkClose("ease +infinito vira padrão",
           StudyLogic.sanitizedFlashcard(
             Flashcard(front: "f", back: "b", easeFactor: .infinity)).easeFactor, 2.5)
checkClose("ease -infinito vira padrão",
           StudyLogic.sanitizedFlashcard(
             Flashcard(front: "f", back: "b", easeFactor: -.infinity)).easeFactor, 2.5)
checkEqual("página gigante do cartão é preservada",
           StudyLogic.sanitizedFlashcard(
             Flashcard(front: "f", back: "b", page: 999_999)).page, 999_999)
let visitedOrder = StudyLogic.sanitized(LibraryData(activity: [
    "2026-12-16": DayActivity(visited: ["b", "a", "b", "c", "a"])
]))
checkEqual("visited dedupe preserva ordem da primeira vez",
           visitedOrder.activity["2026-12-16"]?.visited, ["b", "a", "c"])

// MARK: - Ampliação: Pomodoro

checkEqual("fase foco vai para pausa", PomodoroPhase.focus.next, .breakTime)
checkEqual("fase pausa volta para foco", PomodoroPhase.breakTime.next, .focus)
checkEqual("rótulo fase foco", PomodoroPhase.focus.label, "Foco")
checkEqual("rótulo fase pausa", PomodoroPhase.breakTime.label, "Pausa")
checkEqual("duração da fase de foco",
           StudyLogic.pomodoroPhaseSeconds(phase: .focus, focusMinutes: 25,
                                           breakMinutes: 5), 1500)
checkEqual("duração da fase de pausa",
           StudyLogic.pomodoroPhaseSeconds(phase: .breakTime, focusMinutes: 25,
                                           breakMinutes: 5), 300)
checkEqual("duração de fase com minutos zerados tem mínimo",
           StudyLogic.pomodoroPhaseSeconds(phase: .focus, focusMinutes: 0,
                                           breakMinutes: 0), 60)
checkEqual("duração de fase negativa tem mínimo",
           StudyLogic.pomodoroPhaseSeconds(phase: .breakTime, focusMinutes: -1,
                                           breakMinutes: -5), 60)
checkEqual("crédito 59s decorridos ainda é 0",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25,
                                            remainingSeconds: 25 * 60 - 59), 0)
checkEqual("crédito 60s decorridos é 1",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25,
                                            remainingSeconds: 25 * 60 - 60), 1)
checkEqual("crédito 119s decorridos é 1",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25,
                                            remainingSeconds: 25 * 60 - 119), 1)
checkEqual("crédito restante negativo não passa da sessão",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25,
                                            remainingSeconds: -600), 25)
checkEqual("crédito restante maior que a sessão é 0",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: 25,
                                            remainingSeconds: 999_999), 0)
checkEqual("crédito sessão zero é 0",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: 0,
                                            remainingSeconds: 0), 0)
checkEqual("crédito sessão negativa é 0",
           StudyLogic.pomodoroElapsedCredit(sessionMinutes: -25,
                                            remainingSeconds: -100), 0)
check("crédito sessão gigante não estoura",
      StudyLogic.pomodoroElapsedCredit(sessionMinutes: Int.max,
                                       remainingSeconds: 0) > 0)
check("configure rodando com tempo cheio preserva",
      !StudyLogic.pomodoroShouldResetOnConfigure(isRunning: true,
                                                 remainingSeconds: 300,
                                                 oldFullSeconds: 300))
check("configure parado no meio preserva",
      !StudyLogic.pomodoroShouldResetOnConfigure(isRunning: false,
                                                 remainingSeconds: 299,
                                                 oldFullSeconds: 300))

// MARK: - Ampliação: normalização de texto

checkEqual("normaliza hifenização com CRLF",
           StudyLogic.normalizeSelectedText("infor-\r\nmação"),
           "informação")
checkEqual("normaliza várias hifenizações",
           StudyLogic.normalizeSelectedText("progra-\nmação fun-\ncional"),
           "programação funcional")
checkEqual("normaliza preservando acentos",
           StudyLogic.normalizeSelectedText("função\nquadrática é\nútil"),
           "função quadrática é útil")
checkEqual("normaliza tabs e espaços múltiplos",
           StudyLogic.normalizeSelectedText("um\t\tdois    três"),
           "um dois três")
checkEqual("não junta hífen antes de número",
           StudyLogic.normalizeSelectedText("capítulo-\n3"),
           "capítulo- 3")
checkEqual("hífen no fim sem quebra fica",
           StudyLogic.normalizeSelectedText("bem- vindo"),
           "bem- vindo")
checkEqual("normaliza só espaços e quebras",
           StudyLogic.normalizeSelectedText("   \n\n\t  "), "")
checkEqual("normaliza pontuação preservada",
           StudyLogic.normalizeSelectedText("Olá, mundo!\nTudo bem?"),
           "Olá, mundo! Tudo bem?")
checkEqual("normaliza palavra única com bordas",
           StudyLogic.normalizeSelectedText("\n  Rust  \n"), "Rust")

// MARK: - Ampliação: busca e ordenação da biblioteca

func libraryBook(_ title: String, file: String, total: Int,
                 studied: [Int] = []) -> Book {
    var book = Book(title: title, fileName: file, path: "/tmp/\(file)",
                    totalPages: total)
    book.studiedPages = studied
    return book
}
let library = [
    libraryBook("Cibersegurança", file: "ciber.pdf", total: 100,
                studied: Array(0..<30)),
    libraryBook("Kotlin + Android", file: "kotlin.pdf", total: 100,
                studied: Array(0..<80)),
    libraryBook("Álgebra Linear", file: "algebra.pdf", total: 100,
                studied: Array(0..<80)),
    libraryBook("Rust Completo", file: "rust.pdf", total: 100,
                studied: Array(0..<10)),
]
func visibleTitles(_ query: String, _ sort: LibrarySortOrder) -> [String] {
    StudyLogic.visibleBooks(library, query: query, sort: sort).map(\.title)
}
checkEqual("busca vazia mostra todos na ordem recebida",
           visibleTitles("", .recent),
           ["Cibersegurança", "Kotlin + Android", "Álgebra Linear", "Rust Completo"])
checkEqual("busca só espaços mostra todos",
           visibleTitles("   ", .recent).count, 4)
checkEqual("busca sem acento acha título com acento",
           visibleTitles("ciberseguranca", .recent), ["Cibersegurança"])
checkEqual("busca com acento e maiúscula",
           visibleTitles("ÁLGEBRA", .recent), ["Álgebra Linear"])
checkEqual("busca pelo nome do arquivo",
           visibleTitles("rust.pdf", .recent), ["Rust Completo"])
checkEqual("busca parcial no meio do título",
           visibleTitles("android", .recent), ["Kotlin + Android"])
checkEqual("busca sem resultado",
           visibleTitles("python", .recent), [])
checkEqual("ordenação por título ignora acento na ordem",
           visibleTitles("", .title),
           ["Álgebra Linear", "Cibersegurança", "Kotlin + Android", "Rust Completo"])
checkEqual("ordenação por progresso com desempate por título",
           visibleTitles("", .progress),
           ["Álgebra Linear", "Kotlin + Android", "Cibersegurança", "Rust Completo"])
checkEqual("busca combinada com ordenação por progresso",
           visibleTitles("a", .progress),
           ["Álgebra Linear", "Kotlin + Android", "Cibersegurança"])
checkEqual("biblioteca vazia busca vazia",
           StudyLogic.visibleBooks([], query: "x", sort: .title).count, 0)
let sameTitle = [libraryBook("Igual", file: "a.pdf", total: 10),
                 libraryBook("Igual", file: "b.pdf", total: 10),
                 libraryBook("Igual", file: "c.pdf", total: 10)]
checkEqual("ordenação por título é estável em empate",
           StudyLogic.visibleBooks(sameTitle, query: "", sort: .title)
               .map(\.fileName),
           ["a.pdf", "b.pdf", "c.pdf"])

// MARK: - Ampliação: round-trip grande sintético

let bigStart = Date()
var bigBooks: [Book] = []
for index in 0..<50 {
    var book = Book(title: "Curso \(index)", fileName: "curso-\(index).pdf",
                    path: "/tmp/curso-\(index).pdf", totalPages: 100 + index)
    book.lastPage = index
    book.furthestPage = index + 1
    book.studiedPages = Array(0..<index)
    book.exercisesDone = index * 2
    book.bookmarks = [BookmarkItem(page: index, label: "Página \(index + 1)")]
    book.notes = [PageNote(page: index, text: "nota \(index)")]
    book.addedAt = date(2026, 1, 1)
    bigBooks.append(book)
}
var bigCards: [Flashcard] = []
for index in 0..<500 {
    bigCards.append(Flashcard(bookID: bigBooks[index % 50].id,
                              front: "Pergunta \(index)?",
                              back: "Resposta \(index).",
                              page: index % 100,
                              createdAt: date(2026, 1, 1),
                              dueDate: date(2026, 12, 16),
                              intervalDays: index % 90,
                              easeFactor: 1.3 + Double(index % 17) / 10,
                              repetitions: index % 12,
                              lapses: index % 4))
}
var bigActivity: [String: DayActivity] = [:]
for offset in 0..<365 {
    let day = utcCalendar.date(byAdding: .day, value: -offset, to: today)!
    bigActivity[DayKey.string(for: day, calendar: utcCalendar)] =
        DayActivity(pages: offset % 20, minutes: offset % 60,
                    reviews: offset % 15, visited: ["livro:\(offset)"])
}
let bigLibrary = LibraryData(books: bigBooks, flashcards: bigCards,
                             activity: bigActivity,
                             settings: AppSettings(dailyPageGoal: 20,
                                                   dailyMinuteGoal: 60,
                                                   focusMinutes: 50,
                                                   breakMinutes: 10))
do {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let raw = try encoder.encode(bigLibrary)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let restored = try decoder.decode(LibraryData.self, from: raw)
    checkEqual("round-trip grande: livros", restored.books.count, 50)
    checkEqual("round-trip grande: flashcards", restored.flashcards.count, 500)
    checkEqual("round-trip grande: dias de atividade",
               restored.activity.count, 365)
    checkEqual("round-trip grande: soma de páginas estudadas",
               restored.books.reduce(0) { $0 + $1.studiedPages.count },
               bigBooks.reduce(0) { $0 + $1.studiedPages.count })
    checkEqual("round-trip grande: soma de lapsos",
               restored.flashcards.reduce(0) { $0 + $1.lapses },
               bigCards.reduce(0) { $0 + $1.lapses })
    checkEqual("round-trip grande: último livro",
               restored.books.last?.title, "Curso 49")
    checkEqual("round-trip grande: última nota",
               restored.books.last?.notes.first?.text, "nota 49")
    checkEqual("round-trip grande: re-encode idêntico",
               try encoder.encode(restored), raw)
    let cleaned = StudyLogic.sanitized(restored)
    checkEqual("round-trip grande: sanitização não perde livros",
               cleaned.books.count, 50)
    checkEqual("round-trip grande: sanitização não perde cartões",
               cleaned.flashcards.count, 500)
    check("round-trip grande: JSON tem tamanho razoável", raw.count > 100_000)
} catch {
    check("round-trip grande (\(error))", false)
}
check("round-trip grande: tempo razoável (< 5s)",
      Date().timeIntervalSince(bigStart) < 5)


// MARK: - Regressões da auditoria ampla

// Fácil (4d) seguido de Bom não pode regredir o intervalo para 3d.
let easyThenGoodBase = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now)
let afterEasy = SpacedRepetition.schedule(card: easyThenGoodBase, grade: .easy, now: now, calendar: utcCalendar)
checkEqual("auditoria: Fácil inicial = 4 dias", afterEasy.intervalDays, 4)
let afterEasyGood = SpacedRepetition.schedule(card: afterEasy, grade: .good, now: now, calendar: utcCalendar)
check("auditoria: Bom depois de Fácil não regride (\(afterEasyGood.intervalDays)d >= 5d)",
      afterEasyGood.intervalDays >= 5)
// Dado inconsistente (reps=1, intervalo gigante) também não colapsa.
let inconsistent = Flashcard(front: "f", back: "b", intervalDays: 3650, repetitions: 1)
check("auditoria: Bom com intervalo gigante não colapsa",
      SpacedRepetition.previewIntervalDays(card: inconsistent, grade: .good) >= 3650)

// DST sem meia-noite (Santiago, 2026-09-06): vencimento não adianta um dia.
var santiago = Calendar(identifier: .gregorian)
santiago.timeZone = TimeZone(identifier: "America/Santiago")!
let sep5 = santiago.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 12))!
let dueSep6 = SpacedRepetition.dueDate(intervalDays: 1, now: sep5, calendar: santiago)
let dueSep6Day = santiago.dateComponents([.day, .hour], from: dueSep6)
checkEqual("auditoria: due em DST cai no dia 6", dueSep6Day.day ?? -1, 6)
let cardDueSep6 = Flashcard(front: "f", back: "b", createdAt: sep5, dueDate: dueSep6)
check("auditoria: cartão de amanhã não vence hoje (DST)",
      !SpacedRepetition.isDue(cardDueSep6, now: sep5, calendar: santiago))
let sep6Morning = santiago.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 9))!
check("auditoria: cartão vence no dia certo (DST)",
      SpacedRepetition.isDue(cardDueSep6, now: sep6Morning, calendar: santiago))

// Flashcard com bookID órfão perde a origem na sanitização, sem sumir.
let orphanData = LibraryData(flashcards: [
    Flashcard(bookID: UUID(), front: "f", back: "b", page: 3)
])
let orphanClean = StudyLogic.sanitized(orphanData)
checkEqual("auditoria: cartão órfão é mantido", orphanClean.flashcards.count, 1)
check("auditoria: cartão órfão perde origem e página",
      orphanClean.flashcards.first?.bookID == nil && orphanClean.flashcards.first?.page == nil)

// MARK: - Correções da auditoria (A1, A2, A3, B2, B4, B5, B6)

// A1: minuto de leitura exige entrada recente; Pomodoro também.
check("A1 minuto com entrada recente conta",
      StudyLogic.shouldCreditMinute(idleSeconds: 30, appActive: true,
                                    pomodoroCounting: false, documentLoaded: true))
check("A1 minuto no limiar de 120s conta",
      StudyLogic.shouldCreditMinute(idleSeconds: 120, appActive: true,
                                    pomodoroCounting: false, documentLoaded: true))
check("A1 minuto ocioso há 5 min não conta",
      !StudyLogic.shouldCreditMinute(idleSeconds: 300, appActive: true,
                                     pomodoroCounting: false, documentLoaded: true))
check("A1 minuto com app inativo não conta",
      !StudyLogic.shouldCreditMinute(idleSeconds: 0, appActive: false,
                                     pomodoroCounting: false, documentLoaded: true))
check("A1 minuto durante foco do Pomodoro não dobra",
      !StudyLogic.shouldCreditMinute(idleSeconds: 0, appActive: true,
                                     pomodoroCounting: true, documentLoaded: true))
check("A1 minuto sem documento não conta",
      !StudyLogic.shouldCreditMinute(idleSeconds: 0, appActive: true,
                                     pomodoroCounting: false, documentLoaded: false))
check("A1 ociosidade inválida não conta",
      !StudyLogic.shouldCreditMinute(idleSeconds: .nan, appActive: true,
                                     pomodoroCounting: false, documentLoaded: true))

// Atividade configurável: desligada credita como antes; limiar customizado vale.
check("atividade desligada: minuto ocioso conta (comportamento original)",
      StudyLogic.shouldCreditMinute(idleSeconds: 9999, requireActivity: false,
                                    appActive: true, pomodoroCounting: false,
                                    documentLoaded: true))
check("atividade desligada: app inativo continua sem contar",
      !StudyLogic.shouldCreditMinute(idleSeconds: 0, requireActivity: false,
                                     appActive: false, pomodoroCounting: false,
                                     documentLoaded: true))
check("limiar customizado 300s: ocioso há 200s conta",
      StudyLogic.shouldCreditMinute(idleSeconds: 200, thresholdSeconds: 300,
                                    appActive: true, pomodoroCounting: false,
                                    documentLoaded: true))
check("limiar customizado 60s: ocioso há 90s não conta",
      !StudyLogic.shouldCreditMinute(idleSeconds: 90, thresholdSeconds: 60,
                                     appActive: true, pomodoroCounting: false,
                                     documentLoaded: true))
checkEqual("pomodoro limiar customizado 300s: tick ocioso há 200s soma",
           StudyLogic.pomodoroActiveSeconds(previous: 100, tickSeconds: 0.5,
                                            idleSeconds: 200, thresholdSeconds: 300),
           100.5)
checkEqual("pomodoro desligado credita o decorrido",
           StudyLogic.pomodoroCreditMinutes(requireActivity: false, activeSeconds: 0,
                                            sessionMinutes: 25, remainingSeconds: 15 * 60),
           10)
checkEqual("pomodoro ligado credita só o ativo",
           StudyLogic.pomodoroCreditMinutes(requireActivity: true, activeSeconds: 10 * 60,
                                            sessionMinutes: 25, remainingSeconds: 0),
           10)
checkEqual("pomodoro ligado sem atividade não credita",
           StudyLogic.pomodoroCreditMinutes(requireActivity: true, activeSeconds: 0,
                                            sessionMinutes: 25, remainingSeconds: 0),
           0)

// Pomodoro ativo: só acumula tick com entrada recente (limiar 120s).
checkEqual("pomodoro ativo: tick com entrada soma",
           StudyLogic.pomodoroActiveSeconds(previous: 100, tickSeconds: 0.5, idleSeconds: 10),
           100.5)
checkEqual("pomodoro ativo: tick no limiar soma",
           StudyLogic.pomodoroActiveSeconds(previous: 100, tickSeconds: 0.5, idleSeconds: 120),
           100.5)
checkEqual("pomodoro ativo: ocioso não soma",
           StudyLogic.pomodoroActiveSeconds(previous: 100, tickSeconds: 0.5, idleSeconds: 300),
           100)
checkEqual("pomodoro ativo: ociosidade inválida não soma",
           StudyLogic.pomodoroActiveSeconds(previous: 100, tickSeconds: 0.5, idleSeconds: .nan),
           100)
checkEqual("pomodoro ativo: salto de relógio limitado a 65s",
           StudyLogic.pomodoroActiveSeconds(previous: 0, tickSeconds: 3600, idleSeconds: 0),
           65)
checkEqual("pomodoro ativo: tick negativo ignorado",
           StudyLogic.pomodoroActiveSeconds(previous: 100, tickSeconds: -5, idleSeconds: 0),
           100)
// Sessão de 25 min com o dono presente só nos primeiros 10: credita 10.
var activeSim = 0.0
for minute in 0..<25 {
    activeSim = StudyLogic.pomodoroActiveSeconds(
        previous: activeSim, tickSeconds: 60,
        idleSeconds: minute < 10 ? 30 : 600)
}
checkEqual("pomodoro ativo: 10 de 25 min presente credita 10",
           StudyLogic.pomodoroActiveCreditMinutes(activeSeconds: activeSim, sessionMinutes: 25),
           10)
checkEqual("pomodoro ativo: crédito nunca passa da sessão",
           StudyLogic.pomodoroActiveCreditMinutes(activeSeconds: 999_999, sessionMinutes: 25),
           25)
checkEqual("pomodoro ativo: menos de 1 min não credita",
           StudyLogic.pomodoroActiveCreditMinutes(activeSeconds: 59, sessionMinutes: 25), 0)
checkEqual("pomodoro ativo: tempo inválido não credita",
           StudyLogic.pomodoroActiveCreditMinutes(activeSeconds: .nan, sessionMinutes: 25), 0)

// A2: PDF que encolhe não destrói notas/marcadores/estudadas; voltar restaura.
var shrinkBook = Book(title: "S", fileName: "s.pdf", path: "/tmp/s.pdf", totalPages: 100)
shrinkBook.lastPage = 80
shrinkBook.furthestPage = 90
shrinkBook.studiedPages = Array(0..<60)
shrinkBook.bookmarks = [BookmarkItem(page: 10, label: "dentro"),
                        BookmarkItem(page: 75, label: "fora")]
shrinkBook.notes = [PageNote(page: 20, text: "dentro"),
                    PageNote(page: 99, text: "fora")]
shrinkBook.totalPages = 50
StudyLogic.clampBook(&shrinkBook)
checkEqual("A2 posição clampa no arquivo curto", shrinkBook.lastPage, 49)
checkEqual("A2 estudadas além do fim preservadas", shrinkBook.studiedPages.count, 60)
checkEqual("A2 notas além do fim preservadas", shrinkBook.notes.count, 2)
checkEqual("A2 marcadores além do fim preservados", shrinkBook.bookmarks.count, 2)
checkEqual("A2 contagem visível só dentro do arquivo", shrinkBook.visibleStudiedCount, 50)
checkClose("A2 progresso não passa de 100%", shrinkBook.studiedProgress, 1)
checkEqual("A2 notas visíveis filtradas", shrinkBook.visibleNotes.map(\.text), ["dentro"])
checkEqual("A2 marcadores visíveis filtrados", shrinkBook.visibleBookmarks.map(\.label), ["dentro"])
shrinkBook.totalPages = 100
StudyLogic.clampBook(&shrinkBook)
checkEqual("A2 voltar ao original restaura contagem", shrinkBook.visibleStudiedCount, 60)
checkEqual("A2 voltar ao original restaura notas", shrinkBook.visibleNotes.count, 2)
checkClose("A2 progresso restaurado", shrinkBook.studiedProgress, 0.6)

// A3: detector de perda silenciosa e retenção de snapshots.
func lossDetected(_ json: String) -> Bool {
    guard let decoded = decodeLibrary(json) else { return true }
    return StudyLogic.silentLossDetected(rawData: Data(json.utf8), decoded: decoded)
}
check("A3 books como objeto é perda silenciosa", lossDetected(#"{"books": {}}"#))
check("A3 flashcards como texto é perda silenciosa", lossDetected(#"{"flashcards": "oi"}"#))
check("A3 biblioteca vazia válida não é perda", !lossDetected(#"{"books": [], "flashcards": []}"#))
check("A3 JSON antigo sem campos não é perda", !lossDetected(#"{}"#))
check("A3 elemento malformado descartado é detectado",
      lossDetected(#"{"books": [{"title": "ok", "fileName": "a.pdf", "path": "/a.pdf", "totalPages": 3}, 42]}"#))
checkEqual("A3 nome do snapshot diário",
           StudyLogic.snapshotFileName(dayKey: "2026-12-21"), "library-2026-12-21.json")
let snapshotNames = (1...20).map { String(format: "library-2026-12-%02d.json", $0) }
    + ["library.json", "library.json.bak", "library-ontem.json"]
checkEqual("A3 snapshots além de 14 são apagados, resto intocado",
           StudyLogic.snapshotFilesToDelete(fileNames: snapshotNames),
           (1...6).map { String(format: "library-2026-12-%02d.json", $0) })
check("A3 poucos snapshots não apaga nada",
      StudyLogic.snapshotFilesToDelete(fileNames: ["library-2026-12-21.json"]).isEmpty)

// B2: visited de dias passados esvazia; contagens e hoje ficam.
let visitedPruned = StudyLogic.prunedActivity([
    "2026-12-15": DayActivity(pages: 3, minutes: 20, reviews: 2, visited: ["a:1", "a:2"]),
    "2026-12-16": DayActivity(pages: 1, visited: ["a:3"]),
], today: today, calendar: utcCalendar)
checkEqual("B2 visited de ontem esvaziado", visitedPruned["2026-12-15"]?.visited, [])
checkEqual("B2 páginas de ontem mantidas", visitedPruned["2026-12-15"]?.pages, 3)
checkEqual("B2 minutos de ontem mantidos", visitedPruned["2026-12-15"]?.minutes, 20)
checkEqual("B2 revisões de ontem mantidas", visitedPruned["2026-12-15"]?.reviews, 2)
checkEqual("B2 visited de hoje mantido", visitedPruned["2026-12-16"]?.visited, ["a:3"])

// B4: sequência acima de 400 dias com a retenção padrão.
var audit450Activity: [String: DayActivity] = [:]
for offset in 0..<450 {
    let day = utcCalendar.date(byAdding: .day, value: -offset, to: today)!
    audit450Activity[DayKey.string(for: day, calendar: utcCalendar)] = DayActivity(pages: 1)
}
let longPruned = StudyLogic.prunedActivity(audit450Activity, today: today, calendar: utcCalendar)
checkEqual("B4 retenção padrão guarda 450 dias", longPruned.count, 450)
checkEqual("B4 streak de 450 dias não estaciona",
           StudyLogic.streak(activity: longPruned, today: today, calendar: utcCalendar), 450)

// B5: título do livro.
checkEqual("B5 metadado bom é usado",
           StudyLogic.bookTitle(metadataTitle: "Geometria Analítica", fileBaseName: "ga-final"),
           "Geometria Analítica")
checkEqual("B5 título do Word cai para o arquivo",
           StudyLogic.bookTitle(metadataTitle: "Microsoft Word - cap1.docx", fileBaseName: "cap1-EDO"),
           "cap1 EDO")
checkEqual("B5 sigla do arquivo não é estragada",
           StudyLogic.bookTitle(metadataTitle: nil, fileBaseName: "prova-CEFET_EDO"),
           "prova CEFET EDO")
checkEqual("B5 metadado vazio cai para o arquivo",
           StudyLogic.bookTitle(metadataTitle: "  ", fileBaseName: "algebra-linear"),
           "algebra linear")
checkEqual("B5 sem metadado nem nome vira Sem título",
           StudyLogic.bookTitle(metadataTitle: nil, fileBaseName: "-_"), "Sem título")

// B6: desfazer revisão devolve o contador; snapshot restaura o cartão.
checkEqual("B6 desfazer decrementa revisões do dia",
           StudyLogic.activityAfterUndoingReview(DayActivity(reviews: 3)).reviews, 2)
checkEqual("B6 desfazer não deixa revisões negativas",
           StudyLogic.activityAfterUndoingReview(DayActivity(reviews: 0)).reviews, 0)
let undoBase = Flashcard(front: "f", back: "b", createdAt: now, dueDate: now,
                         intervalDays: 30, repetitions: 5)
let undoGraded = SpacedRepetition.schedule(card: undoBase, grade: .easy, now: now,
                                           calendar: utcCalendar)
check("B6 nota muda o agendamento", undoGraded != undoBase)
var undoRestored = undoGraded
undoRestored = undoBase   // é assim que o desfazer restaura: snapshot inteiro
checkEqual("B6 snapshot restaura o cartão exato", undoRestored, undoBase)

// B6: De novo original — mesmo cartão maduro volta a intervalo 0 e vence
// agora (repete na sessão), com repetições zeradas, e reaprende do zero.
let mature60 = Flashcard(front: "f", back: "b", intervalDays: 60,
                         easeFactor: 2.5, repetitions: 6)
let dropped60 = SpacedRepetition.schedule(card: mature60, grade: .again, now: now,
                                          calendar: utcCalendar)
checkEqual("B6 cartão de 60 dias + De novo intervalo 0", dropped60.intervalDays, 0)
checkEqual("B6 De novo vence agora", dropped60.dueDate, now)
checkEqual("B6 De novo zera repetições do maduro", dropped60.repetitions, 0)
let regrown = SpacedRepetition.schedule(card: dropped60, grade: .good, now: now,
                                        calendar: utcCalendar)
checkEqual("B6 De novo → Bom recomeça em 1 dia", regrown.intervalDays, 1)
let regrownEasy = SpacedRepetition.schedule(card: dropped60, grade: .easy, now: now,
                                            calendar: utcCalendar)
checkEqual("B6 De novo → Fácil recomeça em 4 dias", regrownEasy.intervalDays, 4)
for shortInterval in [1, 2] {
    let short = Flashcard(front: "f", back: "b", intervalDays: shortInterval,
                          repetitions: 2)
    checkEqual("B6 cartão de \(shortInterval)d + De novo intervalo 0",
               SpacedRepetition.schedule(card: short, grade: .again, now: now,
                                         calendar: utcCalendar).intervalDays, 0)
}


// MARK: - Markdown: parser, seções e políticas

func mdPlain(_ source: String) -> String {
    MarkdownParser.parse(source).plainText
}

let mdDoc = MarkdownParser.parse("""
# Curso de Kotlin

Introdução do curso.

## Capítulo 1

Texto com **negrito**, *itálico*, `código` e ~~riscado~~.

- item um
- item dois
  - subitem
- [x] tarefa feita
- [ ] tarefa pendente

1. primeiro
2. segundo

> Citação importante

```kotlin
fun main() { println("oi") }
```

## Capítulo 2

| Nome | Valor |
|:-----|------:|
| a    | 1     |
| b    | 2     |

---
""")
checkEqual("MD título do H1", mdDoc.title, "Curso de Kotlin")
checkEqual("MD seções por H2 com introdução", mdDoc.sections.count, 3)
checkEqual("MD seção 0 é a introdução", mdDoc.sections[0].title, "Curso de Kotlin")
checkEqual("MD seção 1 título", mdDoc.sections[1].title, "Capítulo 1")
checkEqual("MD seção 2 título", mdDoc.sections[2].title, "Capítulo 2")
check("MD negrito no texto puro", mdDoc.plainText.contains("negrito"))
check("MD código inline no texto puro", mdDoc.plainText.contains("código"))
check("MD bloco de código preservado", mdDoc.plainText.contains("fun main()"))
check("MD citação preservada", mdDoc.plainText.contains("Citação importante"))
check("MD tabela preservada", mdDoc.plainText.contains("Nome | Valor"))

let mdListItems = mdDoc.sections[1].blocks.compactMap { block -> [MarkdownListItem]? in
    if case .list(let items) = block { return items }
    return nil
}.first ?? []
checkEqual("MD lista com subitem e tarefas", mdListItems.count, 5)
checkEqual("MD subitem nível 1", mdListItems.count > 2 ? mdListItems[2].level : -1, 1)
checkEqual("MD tarefa feita marcada", mdListItems.count > 3 ? mdListItems[3].checked : nil, true)
checkEqual("MD tarefa pendente desmarcada", mdListItems.count > 4 ? mdListItems[4].checked : nil, false)

let mdTable = mdDoc.sections[2].blocks.compactMap { block -> Bool? in
    if case .table(let headers, let alignments, let rows) = block {
        return headers.count == 2 && rows.count == 2
            && alignments == [.left, .right]
    }
    return nil
}.first ?? false
check("MD tabela colunas, linhas e alinhamentos", mdTable)

let mdOnlyTitle = MarkdownParser.parse("# Só título\n\n## Parte A\n\nTexto.\n\n## Parte B\n\nMais.")
checkEqual("MD H1 sozinho não vira seção fantasma", mdOnlyTitle.sections.count, 2)
checkEqual("MD primeira seção é Parte A", mdOnlyTitle.sections[0].title, "Parte A")

let mdH1Chapters = MarkdownParser.parse("# Cap 1\n\nTexto.\n\n# Cap 2\n\nTexto.")
checkEqual("MD sem H2 seções por H1", mdH1Chapters.sections.count, 2)

let mdNoHeadings = MarkdownParser.parse("Só um parágrafo.\n\nOutro parágrafo.")
checkEqual("MD sem títulos é uma seção só", mdNoHeadings.sections.count, 1)
check("MD sem títulos mantém o texto", mdNoHeadings.plainText.contains("Outro parágrafo"))

let mdFrontMatter = MarkdownParser.parse("---\ntitle: \"Meu Curso\"\nautor: Sandro\n---\n\n# Outro\n\nTexto.")
checkEqual("MD título do front matter", mdFrontMatter.title, "Meu Curso")
check("MD front matter não aparece no texto", !mdFrontMatter.plainText.contains("autor"))

let mdSetext = MarkdownParser.parse("Título Setext\n===\n\nTexto.\n\nSubtítulo\n---\n\nMais.")
checkEqual("MD setext título", mdSetext.title, "Título Setext")
checkEqual("MD setext seções", mdSetext.sections.count, 2)

checkEqual("MD ênfase aninhada", mdPlain("**negrito com *itálico* dentro**"),
           "negrito com itálico dentro")
checkEqual("MD underscore em palavra não enfatiza", mdPlain("snake_case_aqui"),
           "snake_case_aqui")
checkEqual("MD escape de asterisco", mdPlain("\\*não é itálico\\*"),
           "*não é itálico*")
checkEqual("MD entidades", mdPlain("a &amp; b &lt; c &#65;"), "a & b < c A")
check("MD HTML vira texto literal",
      mdPlain("<script>alert(1)</script>").contains("<script>"))
check("MD comentário HTML some", !mdPlain("antes <!-- segredo --> depois").contains("segredo"))

let mdLinks = MarkdownParser.parse(
    "[site](https://exemplo.com) e [ref][r1] e [atalho]\n\n[r1]: https://exemplo.org\n[atalho]: https://exemplo.net")
let mdLinkDestinations = mdLinks.sections[0].blocks.flatMap { block -> [String] in
    guard case .paragraph(let inlines) = block else { return [] }
    return inlines.compactMap { inline in
        if case .link(_, let destination) = inline { return destination }
        return nil
    }
}
checkEqual("MD links inline, referência e atalho", mdLinkDestinations,
           ["https://exemplo.com", "https://exemplo.org", "https://exemplo.net"])

checkEqual("MD link https permitido",
           MarkdownLinkPolicy.classify("https://exemplo.com/x"),
           .web(URL(string: "https://exemplo.com/x")!))
checkEqual("MD link javascript bloqueado",
           MarkdownLinkPolicy.classify("javascript:alert(1)"), .blocked)
checkEqual("MD link file bloqueado",
           MarkdownLinkPolicy.classify("file:///etc/passwd"), .blocked)
checkEqual("MD link relativo bloqueado",
           MarkdownLinkPolicy.classify("../outro.md"), .blocked)
checkEqual("MD link âncora", MarkdownLinkPolicy.classify("#capitulo-1"),
           .anchor("capitulo-1"))
checkEqual("MD slug com acento", MarkdownLinkPolicy.slug("Capítulo 1: Introdução!"),
           "capitulo-1-introducao")

checkEqual("MD imagem local relativa",
           MarkdownImagePolicy.classify("imagens/foto.png"),
           .localRelative(path: "imagens/foto.png"))
checkEqual("MD imagem com espaço codificado",
           MarkdownImagePolicy.classify("minha%20foto.jpg"),
           .localRelative(path: "minha foto.jpg"))
checkEqual("MD imagem remota não baixa",
           MarkdownImagePolicy.classify("https://exemplo.com/foto.png"), .remote)
checkEqual("MD imagem data bloqueada",
           MarkdownImagePolicy.classify("data:image/png;base64,AAAA"), .blocked)
checkEqual("MD imagem absoluta bloqueada",
           MarkdownImagePolicy.classify("/etc/foto.png"), .blocked)
checkEqual("MD imagem svg bloqueada",
           MarkdownImagePolicy.classify("desenho.svg"), .blocked)

let mdSearch = MarkdownSearch.ranges(of: "capitulo", in: "Capítulo 1 e capítulo 2 e CAPITULO 3")
checkEqual("MD busca sem acento nem caixa", mdSearch.ranges.count, 3)
check("MD busca sem truncar", !mdSearch.truncated)
let mdSearchCapped = MarkdownSearch.ranges(
    of: "a", in: String(repeating: "a ", count: 600), limit: 500)
checkEqual("MD busca respeita o teto", mdSearchCapped.ranges.count, 500)
check("MD busca avisa truncamento", mdSearchCapped.truncated)
checkEqual("MD busca vazia", MarkdownSearch.ranges(of: "  ", in: "texto").ranges.count, 0)

check("MD só com imagem tem conteúdo visível",
      MarkdownParser.parse("![](foto.png)").hasVisibleContent)
check("MD vazio sem conteúdo visível",
      !MarkdownParser.parse("  \n\n").hasVisibleContent)
checkEqual("MD corrida de asteriscos não trava nem some",
           mdPlain("a" + String(repeating: "*", count: 5000)).count, 5001)
checkEqual("MD linha de crases não trava nem some",
           mdPlain(String(repeating: "`", count: 5000)).count, 5000)
checkEqual("MD colchetes sem fechar não travam",
           mdPlain(String(repeating: "[", count: 5000)).count, 5000)

checkEqual("MD decode UTF-8 com BOM",
           MarkdownParser.decodeText(Data([0xEF, 0xBB, 0xBF]) + Data("olá".utf8)), "olá")
checkEqual("MD decode Windows-1252",
           MarkdownParser.decodeText(Data([0x63, 0x61, 0x66, 0xE9])), "café")

// Livro Markdown reusa os campos de página como seções, sem quebrar JSON antigo.
let oldBookJSON = """
{"books":[{"id":"11111111-1111-1111-1111-111111111111","title":"Kotlin",
"fileName":"kotlin.pdf","path":"/tmp/kotlin.pdf","totalPages":10}],
"flashcards":[],"activity":{},"settings":{}}
"""
checkEqual("JSON antigo sem kind vira PDF",
           decodeLibrary(oldBookJSON)?.books.first?.kind, .pdf)
let mdBookJSON = """
{"books":[{"id":"22222222-2222-2222-2222-222222222222","title":"Notas",
"fileName":"notas.md","path":"/tmp/notas.md","totalPages":4,"kind":"markdown",
"studiedPages":[0,2],"lastPage":2}],
"flashcards":[],"activity":{},"settings":{}}
"""
let decodedMDBook = decodeLibrary(mdBookJSON)?.books.first
checkEqual("JSON com kind markdown", decodedMDBook?.kind, .markdown)
checkEqual("MD unidade é seção", decodedMDBook?.unitName, "seção")
checkClose("MD progresso por seções", decodedMDBook?.studiedProgress ?? -1, 0.5)
checkEqual("extensão md", BookKind.forFileExtension("MD"), .markdown)
checkEqual("extensão markdown", BookKind.forFileExtension("markdown"), .markdown)
checkEqual("extensão pdf", BookKind.forFileExtension("pdf"), .pdf)
check("extensão txt recusada", BookKind.forFileExtension("txt") == nil)

// MD editado e encolhido: clamp preserva o que ficou além do novo total.
var shrunkMD = Book(title: "Notas", fileName: "notas.md", path: "/tmp/notas.md",
                    totalPages: 2, kind: .markdown)
shrunkMD.studiedPages = [0, 1, 3]
shrunkMD.notes = [PageNote(page: 3, text: "nota da seção que sumiu",
                           updatedAt: Date(timeIntervalSince1970: 1000))]
shrunkMD.bookmarks = [BookmarkItem(page: 3, label: "Seção 4",
                                   createdAt: Date(timeIntervalSince1970: 1000))]
StudyLogic.clampBook(&shrunkMD)
checkEqual("MD encolhido preserva estudadas além do total", shrunkMD.studiedPages, [0, 1, 3])
checkEqual("MD encolhido contagem visível limitada", shrunkMD.visibleStudiedCount, 2)
checkEqual("MD encolhido preserva nota além do total", shrunkMD.notes.count, 1)
checkEqual("MD encolhido nota fora da exibição", shrunkMD.visibleNotes.count, 0)


// MARK: - Fórmulas LaTeX no Markdown

func mathSources(_ source: String) -> [String] {
    var found: [String] = []
    func walkInlines(_ inlines: [MarkdownInline]) {
        for inline in inlines {
            switch inline {
            case .math(let mathSource, _):
                found.append(mathSource)
            case .strong(let children), .emphasis(let children),
                 .strikethrough(let children), .link(let children, _):
                walkInlines(children)
            default:
                break
            }
        }
    }
    func walkBlocks(_ blocks: [MarkdownBlock]) {
        for block in blocks {
            switch block {
            case .heading(_, let inlines), .paragraph(let inlines):
                walkInlines(inlines)
            case .list(let items):
                items.forEach { walkInlines($0.inlines) }
            case .blockquote(let inner):
                walkBlocks(inner)
            case .table(let headers, _, let rows):
                headers.forEach(walkInlines)
                rows.forEach { $0.forEach(walkInlines) }
            case .mathBlock(let mathSource):
                found.append(mathSource)
            case .codeBlock, .thematicBreak:
                break
            }
        }
    }
    for section in MarkdownParser.parse(source).sections {
        walkBlocks(section.blocks)
    }
    return found
}

// Fixture no formato do MinerU (arquivo de teste do leitor).
let mineruDoc = """
# Teste

Inline: a distância entre $P=(x_1,y_1)$ e $Q=(x_2,y_2)$ é $d(P,Q)=\\sqrt{(x_2-x_1)^2+(y_2-y_1)^2}$.

$$
\\|\\vec{a}\\|^2 - k^2\\|\\vec{b}\\|^2 = 0
$$

$$
\\begin{matrix}
1 & 2 & 3 \\\\
4 & 5 & 6 \\\\
7 & 8 & 9
\\end{matrix}
$$
"""
checkEqual("LaTeX MinerU: fórmulas encontradas", mathSources(mineruDoc).count, 5)
check("LaTeX MinerU: todas parseiam",
      mathSources(mineruDoc).allSatisfy { LaTeXParser.parse($0) != nil })

// Estrutura da árvore.
checkEqual("LaTeX fração",
           LaTeXParser.parse("\\frac{a}{b}"),
           .row([.fraction(numerator: .row([.text("a", style: .variable)]),
                           denominator: .row([.text("b", style: .variable)]),
                           rule: true)]))
check("LaTeX raiz com índice",
      LaTeXParser.parse("\\sqrt[3]{x}") != nil)
check("LaTeX somatório com limites", {
    guard case .row(let items)? = LaTeXParser.parse("\\sum_{i=1}^{n} i"),
          case .bigOperator("∑", let lower, let upper, true) = items[0]
    else { return false }
    return lower != nil && upper != nil
}())
check("LaTeX integral limites ao lado", {
    guard case .row(let items)? = LaTeXParser.parse("\\int_0^1 f(x) dx"),
          case .bigOperator("∫", let lower, let upper, false) = items[0]
    else { return false }
    return lower != nil && upper != nil
}())
check("LaTeX sub e sobre juntos",
      LaTeXParser.parse("x_i^2") == LaTeXParser.parse("x^2_i"))
check("LaTeX gregas e operadores",
      LaTeXParser.parse("\\alpha\\beta\\pi\\theta \\cdot \\times \\leq \\geq \\neq \\infty \\rightarrow") != nil)
check("LaTeX pmatrix", {
    guard case .row(let items)? = LaTeXParser.parse(
        "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}"),
          case .matrix(.parentheses, let rows) = items[0]
    else { return false }
    return rows.count == 2 && rows[0].count == 2
}())
check("LaTeX cases e aligned",
      LaTeXParser.parse("\\begin{cases} x & a>0 \\\\ -x & a<0 \\end{cases}") != nil
        && LaTeXParser.parse("\\begin{aligned} a &= b \\\\ c &= d \\end{aligned}") != nil)
check("LaTeX left/right e text",
      LaTeXParser.parse("\\left(\\frac{a}{b}\\right) \\text{ se } x>0") != nil)
check("LaTeX aninhado profundo",
      LaTeXParser.parse("\\frac{\\sqrt{x^{2}+y_{i}^{2}}}{\\sum_{k=1}^{n} a_k}") != nil)
check("LaTeX mathbb e funções",
      LaTeXParser.parse("\\mathbb{R} \\sin x + \\lim_{x \\to 0} f(x)") != nil)
check("LaTeX binom e chapéu",
      LaTeXParser.parse("\\binom{n}{k} \\hat{x} \\bar{y} \\tilde{z}") != nil)

// Inválidas e fora do subconjunto: nil (leitor mostra o original).
check("LaTeX comando desconhecido cai para texto",
      LaTeXParser.parse("\\comandoqueexistenao{x}") == nil)
check("LaTeX input inerte (fallback)",
      LaTeXParser.parse("\\input{/etc/passwd}") == nil)
check("LaTeX href inerte (fallback)",
      LaTeXParser.parse("\\href{https://exemplo.com}{x}") == nil)
check("LaTeX write inerte (fallback)",
      LaTeXParser.parse("\\write18{rm -rf}") == nil)
check("LaTeX chave sem fechar", LaTeXParser.parse("\\frac{a}{b") == nil)
check("LaTeX script sem base", LaTeXParser.parse("^2") == nil)
check("LaTeX script repetido", LaTeXParser.parse("x^2^3") == nil)
check("LaTeX ambiente sem fim",
      LaTeXParser.parse("\\begin{pmatrix} a") == nil)
check("LaTeX vazio", LaTeXParser.parse("   ") == nil)
check("LaTeX profundidade patológica",
      LaTeXParser.parse(String(repeating: "\\frac{", count: 200) + "x"
                        + String(repeating: "}{y}", count: 200)) == nil)
check("LaTeX tamanho patológico",
      LaTeXParser.parse(String(repeating: "x+", count: 5_000)) == nil)

// Cifrão que não é fórmula.
checkEqual("MD preço não vira fórmula",
           mathSources("Custa R$ 10 e R$ 20 no total.").count, 0)
checkEqual("MD preço colado não vira fórmula",
           mathSources("Custa R$10,00 e R$20,00.").count, 0)
checkEqual("MD frase entre cifrões não vira fórmula",
           mathSources("Ele pagou $10 e R$20 ontem.").count, 0)
checkEqual("MD cifrão escapado",
           mathSources("Preço: \\$x\\$ literal.").count, 0)
check("MD cifrão escapado aparece no texto",
      mdPlain("Preço: \\$x\\$ literal.").contains("$x$"))
checkEqual("MD código inline não interpreta fórmula",
           mathSources("Use `$x^2$` no código.").count, 0)
checkEqual("MD bloco de código não interpreta fórmula",
           mathSources("```\n$x^2$\n```").count, 0)
checkEqual("MD fórmula inline simples",
           mathSources("Vale $x^2 + y^2 = r^2$ aqui."), ["x^2 + y^2 = r^2"])
checkEqual("MD fórmula display na linha",
           mathSources("$$\\frac{a}{b} = \\sqrt{c}$$"), ["\\frac{a}{b} = \\sqrt{c}"])
checkEqual("MD fórmula display multilinha",
           mathSources("$$\na+b\n$$").count, 1)
checkEqual("MD display sem fechar vira texto",
           mathSources("$$\na+b\n\nTexto depois.").count, 0)
checkEqual("MD parênteses LaTeX",
           mathSources("Vale \\(x_i\\) e \\[y_j\\].").count, 2)
checkEqual("MD fórmula em lista e tabela",
           mathSources("- item $a_1$\n\n| C | E |\n|---|---|\n| elipse | $x^2/a^2=1$ |").count, 2)
check("MD texto puro guarda a fórmula",
      mdPlain("Vale $x^2$ aqui.").contains("$x^2$"))

// Busca e seleção sobre a fórmula renderizada.
let renderedText = "antes \u{FFFC} depois"
let renderedFormulas = [RenderedFormula(
    range: NSRange(location: 6, length: 1),
    source: "\\frac{a}{b}", display: false)]
checkEqual("Busca acha termo dentro da fórmula",
           FormulaText.searchRanges(of: "frac", in: renderedText,
                                    formulas: renderedFormulas).ranges,
           [NSRange(location: 6, length: 1)])
checkEqual("Busca comum continua funcionando",
           FormulaText.searchRanges(of: "depois", in: renderedText,
                                    formulas: renderedFormulas).ranges.count, 1)
checkEqual("Seleção expande para o LaTeX original",
           FormulaText.expandSelection(
               renderedText,
               range: NSRange(location: 0, length: 14),
               formulas: renderedFormulas),
           "antes $\\frac{a}{b}$ depois")
checkEqual("Seleção sem fórmula intacta",
           FormulaText.expandSelection(
               renderedText,
               range: NSRange(location: 8, length: 6),
               formulas: renderedFormulas),
           "depois")

// Entrada tolerante (Postel) e validação na hora.
checkEqual("Postel página simples",
           StudyLogic.parsePageInput("12", totalPages: 300), .value(12))
checkEqual("Postel página com espaços",
           StudyLogic.parsePageInput("  12  ", totalPages: 300), .value(12))
checkEqual("Postel página com prefixo",
           StudyLogic.parsePageInput("p. 12", totalPages: 300), .value(12))
checkEqual("Postel página com total escrito",
           StudyLogic.parsePageInput("12/300", totalPages: 300), .value(12))
checkEqual("Postel página com zeros à esquerda",
           StudyLogic.parsePageInput("012", totalPages: 300), .value(12))
checkEqual("Postel seção escrita por extenso ao redor",
           StudyLogic.parsePageInput("seção 3", totalPages: 20), .value(3))
checkEqual("Postel página além do total limita e avisa",
           StudyLogic.parsePageInput("999", totalPages: 300),
           .clamped(300, requested: 999))
checkEqual("Postel página zero limita para a primeira",
           StudyLogic.parsePageInput("0", totalPages: 300),
           .clamped(1, requested: 0))
checkEqual("Postel página negativa limita para a primeira",
           StudyLogic.parsePageInput("-5", totalPages: 300),
           .clamped(1, requested: -5))
checkEqual("Postel sem número é inválido",
           StudyLogic.parsePageInput("abc", totalPages: 300), .invalid)
checkEqual("Postel vazio é inválido",
           StudyLogic.parsePageInput("   ", totalPages: 300), .invalid)
checkEqual("Postel total desconhecido não quebra",
           StudyLogic.parsePageInput("5", totalPages: 0),
           .clamped(1, requested: 5))
checkEqual("Postel meta com unidade",
           StudyLogic.parseTolerantInteger("20 páginas", range: 1...200),
           .value(20))
checkEqual("Postel minutos com unidade",
           StudyLogic.parseTolerantInteger("30 min", range: 5...600),
           .value(30))
checkEqual("Postel meta acima do limite",
           StudyLogic.parseTolerantInteger("999", range: 1...200),
           .clamped(200, requested: 999))
checkEqual("Postel milhar com ponto",
           StudyLogic.parseTolerantInteger("1.000", range: 5...600),
           .clamped(600, requested: 1000))
checkEqual("Postel decimal com vírgula trunca",
           StudyLogic.parseTolerantInteger("12,5", range: 1...200),
           .value(12))
checkEqual("Postel número absurdo sem overflow",
           StudyLogic.parseTolerantInteger("99999999999999999999",
                                           range: 1...200),
           .clamped(200, requested: 1_000_000_000))
checkEqual("Postel hífen solto não vira sinal",
           StudyLogic.parsePageInput("página - 12", totalPages: 300),
           .value(12))
checkEqual("Postel resolvedValue inválido é nil",
           StudyLogic.TolerantNumberResult.invalid.resolvedValue, nil)
checkEqual("Título arrumado colapsa espaços e quebras",
           StudyLogic.cleanedTitle("  Geometria\n\n  Analítica   I "),
           "Geometria Analítica I")
checkEqual("Título só de espaços fica vazio",
           StudyLogic.cleanedTitle("   \n  "), "")
checkEqual("Título normal intacto",
           StudyLogic.cleanedTitle("Cálculo I"), "Cálculo I")

// Progresso visível: importação e busca.
checkClose("Importação fração metade",
           StudyLogic.importProgressFraction(completed: 2, total: 4), 0.5)
checkClose("Importação fração sem arquivos",
           StudyLogic.importProgressFraction(completed: 0, total: 0), 0)
checkClose("Importação fração com teto",
           StudyLogic.importProgressFraction(completed: 9, total: 4), 1)
checkEqual("Importação rótulo com faltantes",
           StudyLogic.importProgressLabel(current: 2, total: 5,
                                          fileName: "calculo.pdf"),
           "Lendo arquivo 2 de 5: calculo.pdf • faltam 3 arquivos")
checkEqual("Importação rótulo último arquivo",
           StudyLogic.importProgressLabel(current: 5, total: 5,
                                          fileName: "calculo.pdf"),
           "Lendo arquivo 5 de 5: calculo.pdf")
checkEqual("Importação rótulo falta um",
           StudyLogic.importProgressLabel(current: 4, total: 5,
                                          fileName: "calculo.pdf"),
           "Lendo arquivo 4 de 5: calculo.pdf • falta 1 arquivo")
checkEqual("Importação rótulo arquivo único",
           StudyLogic.importProgressLabel(current: 1, total: 1,
                                          fileName: "notas.md"),
           "Lendo arquivo 1 de 1: notas.md")
checkEqual("Busca rótulo sem resultados ainda",
           StudyLogic.searchProgressLabel(found: 0), "Buscando…")
checkEqual("Busca rótulo um resultado",
           StudyLogic.searchProgressLabel(found: 1),
           "Buscando… 1 resultado até agora")
checkEqual("Busca rótulo vários resultados",
           StudyLogic.searchProgressLabel(found: 42),
           "Buscando… 42 resultados até agora")

print("")
print("\(checks - failures)/\(checks) verificações passaram")
if failures > 0 {
    print("\(failures) FALHA(S)")
    exit(1)
}
print("TODOS OS TESTES DE LÓGICA PASSARAM")
