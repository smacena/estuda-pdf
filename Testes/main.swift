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
    checkEqual("livro malformado é descartado, o bom fica", decoded.books.map(\.title), ["Bom"])
    checkEqual("marcador malformado é descartado", decoded.books.first?.bookmarks.count, 1)
    checkEqual("nota malformada é descartada", decoded.books.first?.notes.count, 1)
    checkEqual("flashcard malformado é descartado", decoded.flashcards.count, 1)
    checkEqual("flashcard bom sobrevive", decoded.flashcards.first?.front, "Pergunta?")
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
], today: today, calendar: utcCalendar)
checkEqual("poda remove atividade com mais de 400 dias", pruned.count, 1)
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
                       BookmarkItem(page: 2, label: "dentro"),
                       BookmarkItem(page: 2, label: "duplicado")]
clampBook.notes = [PageNote(page: 99, text: "fora"), PageNote(page: 0, text: "dentro")]
StudyLogic.clampBook(&clampBook)
checkEqual("clamp lastPage", clampBook.lastPage, 9)
checkEqual("clamp furthestPage", clampBook.furthestPage, 0)
checkEqual("clamp studiedPages dedupe+filtro+ordem", clampBook.studiedPages, [1, 3])
checkEqual("clamp exercisesDone", clampBook.exercisesDone, 0)
checkEqual("clamp marcadores", clampBook.bookmarks.map(\.label), ["dentro"])
checkEqual("clamp notas", clampBook.notes.map(\.text), ["dentro"])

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

// De novo: mesma sessão, zera repetições, ease -0,20, lapso só se já aprendido
let againNew = scheduled(newCard, .again)
checkEqual("De novo cartão novo intervalo 0", againNew.intervalDays, 0)
checkEqual("De novo cartão novo sem lapso", againNew.lapses, 0)
checkClose("De novo ease -0,20", againNew.easeFactor, 2.3)
check("De novo vence agora", againNew.dueDate == now)
let learned = Flashcard(front: "f", back: "b", intervalDays: 20,
                        easeFactor: 2.5, repetitions: 4, lapses: 1)
let againLearned = scheduled(learned, .again)
checkEqual("De novo zera repetições", againLearned.repetitions, 0)
checkEqual("De novo conta lapso", againLearned.lapses, 2)
let relearned = scheduled(againLearned, .good)
checkEqual("Depois de De novo, Bom volta a 1 dia", relearned.intervalDays, 1)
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

print("")
print("\(checks - failures)/\(checks) verificações passaram")
if failures > 0 {
    print("\(failures) FALHA(S)")
    exit(1)
}
print("TODOS OS TESTES DE LÓGICA PASSARAM")
