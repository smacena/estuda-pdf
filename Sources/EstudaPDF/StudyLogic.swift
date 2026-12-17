import Foundation

/// Regras puras de estudo, sem SwiftUI/PDFKit/AppKit.
///
/// Este arquivo é compilado também pela suíte em `Testes/` no Linux. Por isso
/// ele só pode depender de Foundation e dos modelos em `Models.swift`: nada de
/// duplicar a lógica no teste, o app e o teste chamam exatamente estas funções.
/// Ordenações da grade de livros (só apresentação; nada é gravado).
enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case recent = "Recentes"
    case progress = "Progresso"
    case title = "Título"

    var id: String { rawValue }
}

/// Fase do Pomodoro. O timer e o som ficam no modelo; a transição e a
/// duração de cada fase são decisões puras testáveis aqui.
enum PomodoroPhase {
    case focus
    case breakTime

    var label: String {
        switch self {
        case .focus: return "Foco"
        case .breakTime: return "Pausa"
        }
    }

    var next: PomodoroPhase {
        switch self {
        case .focus: return .breakTime
        case .breakTime: return .focus
        }
    }
}

enum StudyLogic {
    /// Teto são para índices de página vindos do disco: nenhum PDF real chega
    /// perto disso, e o teto impede overflow em contas como `page + 1` na UI
    /// quando o total de páginas está corrompido/desconhecido.
    static let maximumPageIndex = 10_000_000

    // MARK: - Progresso e páginas

    /// Fração entre 0 e 1, com piso e teto (valor negativo ou acima do total
    /// vindo do disco não pode ir parar num `ProgressView`).
    static func progress(numerator: Int, denominator: Int) -> Double {
        guard denominator > 0 else { return 0 }
        return min(1, max(0, Double(numerator) / Double(denominator)))
    }

    static func isValidPage(totalPages: Int, page: Int) -> Bool {
        page >= 0 && page < totalPages
    }

    /// Ajusta um livro ao total de páginas atual: clamp de posição, filtro de
    /// páginas/marcadores/notas fora do intervalo e deduplicação.
    static func clampBook(_ book: inout Book) {
        book.exercisesDone = min(1_000_000, max(0, book.exercisesDone))
        guard book.totalPages > 0 else {
            // Total desconhecido/corrompido: preserva notas, marcadores e
            // páginas estudadas. O total real é relido do arquivo ao abrir
            // (refreshResolvedFile) e aí sim o clamp completo roda. Só os
            // valores absurdos ganham teto, para `page + 1` nunca estourar.
            book.lastPage = min(maximumPageIndex, max(0, book.lastPage))
            book.furthestPage = min(maximumPageIndex, max(0, book.furthestPage))
            book.studiedPages = Array(Set(book.studiedPages.filter {
                $0 >= 0 && $0 <= maximumPageIndex
            })).sorted()
            book.bookmarks = book.bookmarks.filter {
                $0.page >= 0 && $0.page <= maximumPageIndex
            }
            book.notes = book.notes.filter {
                $0.page >= 0 && $0.page <= maximumPageIndex
            }
            return
        }
        let last = book.totalPages - 1
        book.lastPage = min(max(0, book.lastPage), last)
        book.furthestPage = min(max(0, book.furthestPage), last)
        book.studiedPages = Array(Set(book.studiedPages.filter { $0 >= 0 && $0 <= last })).sorted()

        var seenBookmarkPages = Set<Int>()
        book.bookmarks = book.bookmarks
            .filter { $0.page >= 0 && $0.page <= last }
            .sorted { $0.page < $1.page }
            .filter { seenBookmarkPages.insert($0.page).inserted }

        var seenNotePages = Set<Int>()
        book.notes = book.notes
            .filter { $0.page >= 0 && $0.page <= last }
            .sorted { $0.page < $1.page }
            .filter { seenNotePages.insert($0.page).inserted }
    }

    /// Sanitiza tudo que veio do disco antes de a UI ver: um JSON editado à mão
    /// ou gravado por uma versão com bug não pode quebrar a biblioteca.
    static func sanitized(_ data: LibraryData) -> LibraryData {
        var result = data
        result.schemaVersion = max(2, data.schemaVersion)
        var seenBookIDs = Set<UUID>()
        result.books = data.books
            .filter { seenBookIDs.insert($0.id).inserted }
            .map { book in
                var copy = book
                clampBook(&copy)
                return copy
            }
        result.activity = data.activity.mapValues { activity in
            var copy = activity
            // Tetos generosos: contador corrompido em Int.max não pode
            // estourar no próximo `+= 1` ao registrar atividade.
            copy.pages = min(1_000_000, max(0, activity.pages))
            copy.minutes = min(1_000_000, max(0, activity.minutes))
            copy.reviews = min(1_000_000, max(0, activity.reviews))
            var seen = Set<String>()
            copy.visited = activity.visited.filter { seen.insert($0).inserted }
            return copy
        }
        result.settings = sanitizedSettings(data.settings)
        var seenCardIDs = Set<UUID>()
        let bookIDs = Set(result.books.map(\.id))
        result.flashcards = data.flashcards
            .filter { seenCardIDs.insert($0.id).inserted }
            .map { card in
                var clean = sanitizedFlashcard(card)
                // Origem apontando para livro inexistente (JSON editado):
                // cartão fica sem origem, visível em "Todos".
                if let bookID = clean.bookID, !bookIDs.contains(bookID) {
                    clean.bookID = nil
                    clean.page = nil
                }
                return clean
            }
        return result
    }

    static func sanitizedSettings(_ settings: AppSettings) -> AppSettings {
        AppSettings(
            dailyPageGoal: min(200, max(1, settings.dailyPageGoal)),
            dailyMinuteGoal: min(600, max(5, settings.dailyMinuteGoal)),
            focusMinutes: min(120, max(5, settings.focusMinutes)),
            breakMinutes: min(60, max(1, settings.breakMinutes))
        )
    }

    static func sanitizedFlashcard(_ card: Flashcard) -> Flashcard {
        var copy = card
        copy.intervalDays = min(3650, max(0, card.intervalDays))
        copy.easeFactor = card.easeFactor.isFinite
            ? min(3.0, max(SpacedRepetition.minimumEaseFactor, card.easeFactor))
            : SpacedRepetition.defaultEaseFactor
        copy.repetitions = min(100_000, max(0, card.repetitions))
        copy.lapses = min(100_000, max(0, card.lapses))
        if let page = card.page, page < 0 || page > maximumPageIndex {
            copy.page = nil
        }
        return copy
    }

    // MARK: - Atividade, sequência e poda

    /// Um dia conta para a sequência se houve página, minuto ou revisão.
    static func hasActivity(_ activity: DayActivity?) -> Bool {
        guard let activity else { return false }
        return activity.pages > 0 || activity.minutes > 0 || activity.reviews > 0
    }

    /// Dias seguidos com atividade, contando hoje ou, se hoje ainda não teve
    /// estudo, a partir de ontem (a sequência só quebra depois de um dia
    /// inteiro sem estudar).
    static func streak(activity: [String: DayActivity],
                       today: Date,
                       calendar: Calendar = .current) -> Int {
        let formatter = DayKey.formatter(calendar: calendar)
        func active(on day: Date) -> Bool {
            hasActivity(activity[formatter.string(from: day)])
        }

        var day = calendar.startOfDay(for: today)
        if !active(on: day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  active(on: yesterday) else { return 0 }
            day = yesterday
        }

        var count = 0
        while active(on: day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// Remove atividade mais velha que o limite. As chaves são "yyyy-MM-dd",
    /// então a comparação de texto equivale à comparação de datas.
    static func prunedActivity(_ activity: [String: DayActivity],
                               today: Date,
                               calendar: Calendar = .current,
                               retentionDays: Int = 400) -> [String: DayActivity] {
        guard let cutoff = calendar.date(byAdding: .day, value: -retentionDays, to: today) else {
            return activity
        }
        let cutoffKey = DayKey.string(for: cutoff, calendar: calendar)
        return activity.filter { $0.key >= cutoffKey }
    }

    // MARK: - Busca e ordenação da biblioteca

    /// Filtra por título/nome do arquivo (sem diferenciar maiúsculas nem
    /// acentos) e ordena a grade. "Recentes" preserva a ordem recebida,
    /// que o store já mantém por abertura/adição mais recente.
    static func visibleBooks(_ books: [Book],
                             query rawQuery: String,
                             sort: LibrarySortOrder) -> [Book] {
        let query = rawQuery.trimmingCharacters(in: .whitespaces)
        let filtered: [Book]
        if query.isEmpty {
            filtered = books
        } else {
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            filtered = books.filter {
                $0.title.range(of: query, options: options) != nil
                    || $0.fileName.range(of: query, options: options) != nil
            }
        }
        switch sort {
        case .recent:
            return filtered
        case .progress:
            return filtered.sorted {
                if $0.studiedProgress != $1.studiedProgress {
                    return $0.studiedProgress > $1.studiedProgress
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .title:
            return filtered.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    // MARK: - Pomodoro (decisões puras; timer e som ficam no modelo)

    /// Duração total de uma fase, em segundos (mínimo de 1 minuto por fase).
    static func pomodoroPhaseSeconds(phase: PomodoroPhase,
                                     focusMinutes: Int,
                                     breakMinutes: Int) -> Int {
        max(1, phase == .focus ? focusMinutes : breakMinutes) * 60
    }

    /// Minutos inteiros já estudados numa fase de foco interrompida.
    /// Entradas fora do intervalo (restante negativo ou maior que a sessão,
    /// sessão absurda vinda de ajustes corrompidos) são limitadas à sessão.
    static func pomodoroElapsedCredit(sessionMinutes: Int, remainingSeconds: Int) -> Int {
        let session = min(max(0, sessionMinutes), 1_000_000)
        let remaining = min(max(0, remainingSeconds), session * 60)
        return (session * 60 - remaining) / 60
    }

    /// Ao salvar ajustes, só reinicia o relógio se a fase ainda não começou;
    /// no meio de uma sessão (rodando ou pausada) o restante é preservado.
    static func pomodoroShouldResetOnConfigure(isRunning: Bool,
                                               remainingSeconds: Int,
                                               oldFullSeconds: Int) -> Bool {
        !isRunning && remainingSeconds == oldFullSeconds
    }

    // MARK: - Texto selecionado no PDF

    /// Limpa o texto vindo da seleção do PDFKit para virar flashcard legível:
    /// junta palavra hifenizada no fim da linha ("infor-\nmação" → "informação"),
    /// colapsa quebras/espaços e apara as pontas.
    static func normalizeSelectedText(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n")
        // Hifenização tipográfica: letra + hífen + quebra + letra minúscula.
        // Não mexe em hífen de verdade seguido de maiúscula ou número.
        if let regex = try? NSRegularExpression(pattern: #"(\p{L})-\n(\p{Ll})"#) {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "$1$2"
            )
        }
        result = result.replacingOccurrences(of: "\n", with: " ")
        let collapsed = result
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
