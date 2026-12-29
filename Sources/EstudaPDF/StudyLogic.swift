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

    /// Saneia um livro vindo do disco ou de um arquivo reaberto: tetos para
    /// valores absurdos, deduplicação e clamp da posição de retomada.
    ///
    /// Páginas estudadas, marcadores e notas além do total atual NÃO são
    /// apagados: se o PDF foi substituído por uma edição mais curta (ou um
    /// arquivo parcial), os itens além do novo fim ficam guardados e só são
    /// ignorados na exibição/contagem (ver `Book.visibleStudiedCount` e
    /// afins). Voltar ao arquivo original restaura tudo.
    static func clampBook(_ book: inout Book) {
        book.exercisesDone = min(1_000_000, max(0, book.exercisesDone))
        // Posição de retomada precisa caber no arquivo atual; o resto só
        // ganha teto contra valores absurdos, para `page + 1` nunca estourar.
        if book.totalPages > 0 {
            book.lastPage = min(max(0, book.lastPage), book.totalPages - 1)
        } else {
            book.lastPage = min(maximumPageIndex, max(0, book.lastPage))
        }
        book.furthestPage = min(maximumPageIndex, max(0, book.furthestPage))
        book.studiedPages = Array(Set(book.studiedPages.filter {
            $0 >= 0 && $0 <= maximumPageIndex
        })).sorted()

        // Desempate definido na deduplicação (JSON editado à mão pode ter
        // duplicados): marcador mais antigo fica; nota mais recente fica.
        var seenBookmarkPages = Set<Int>()
        book.bookmarks = book.bookmarks
            .filter { $0.page >= 0 && $0.page <= maximumPageIndex }
            .sorted {
                if $0.page != $1.page { return $0.page < $1.page }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            .filter { seenBookmarkPages.insert($0.page).inserted }

        var seenNotePages = Set<Int>()
        book.notes = book.notes
            .filter { $0.page >= 0 && $0.page <= maximumPageIndex }
            .sorted {
                if $0.page != $1.page { return $0.page < $1.page }
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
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
            breakMinutes: min(60, max(1, settings.breakMinutes)),
            requireActivityForMinutes: settings.requireActivityForMinutes,
            idleThresholdSeconds: min(3600, max(30, settings.idleThresholdSeconds))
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
        func active(on day: Date) -> Bool {
            hasActivity(activity[DayKey.string(for: day, calendar: calendar)])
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

    /// Remove atividade mais velha que o limite e esvazia o `visited` dos
    /// dias passados (só o de hoje é consultado; guardar o resto só inchava
    /// o JSON). Páginas/minutos/revisões antigos ficam, para o streak.
    /// As chaves são "yyyy-MM-dd", então comparar texto equivale a comparar datas.
    /// A retenção é longa (1500 dias) para a sequência não estacionar em ~400.
    static func prunedActivity(_ activity: [String: DayActivity],
                               today: Date,
                               calendar: Calendar = .current,
                               retentionDays: Int = 1500) -> [String: DayActivity] {
        guard let cutoff = calendar.date(byAdding: .day, value: -retentionDays, to: today) else {
            return activity
        }
        let cutoffKey = DayKey.string(for: cutoff, calendar: calendar)
        let todayKey = DayKey.string(for: today, calendar: calendar)
        var result: [String: DayActivity] = [:]
        for (key, day) in activity where key >= cutoffKey {
            var copy = day
            if key < todayKey {
                copy.visited = []
            }
            result[key] = copy
        }
        return result
    }

    /// O minuto de leitura só conta com entrada recente do usuário: deixar o
    /// PDF aberto e sair do computador não infla a meta nem a sequência.
    /// (O Pomodoro segue a mesma regra, ver `pomodoroActiveSeconds`.)
    /// Com `requireActivity` desligado nos Ajustes, volta o comportamento
    /// original: conta o minuto com o app ativo, sem olhar a ociosidade.
    static func shouldCreditMinute(idleSeconds: Double,
                                   thresholdSeconds: Double = 120,
                                   requireActivity: Bool = true,
                                   appActive: Bool,
                                   pomodoroCounting: Bool,
                                   documentLoaded: Bool) -> Bool {
        guard appActive, !pomodoroCounting, documentLoaded else { return false }
        guard requireActivity else { return true }
        return idleSeconds.isFinite && idleSeconds <= thresholdSeconds
    }

    /// Atividade do dia depois de desfazer uma revisão de flashcard.
    static func activityAfterUndoingReview(_ activity: DayActivity) -> DayActivity {
        var copy = activity
        copy.reviews = max(0, activity.reviews - 1)
        return copy
    }

    // MARK: - Título do livro na importação

    /// Título exibido: metadado do PDF quando presta; senão o nome do arquivo
    /// (sem extensão), trocando `-`/`_` por espaço e mantendo a caixa
    /// original — `.capitalized` estragava siglas como EDO e CEFET.
    /// Título de exportação do Word ("Microsoft Word - cap1.docx") é lixo
    /// de metadado e cai para o nome do arquivo.
    static func bookTitle(metadataTitle: String?, fileBaseName: String) -> String {
        let fallback = fileBaseName
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let metadata = metadataTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isWordExport = metadata.lowercased().hasPrefix("microsoft word")
        if !metadata.isEmpty, !isWordExport {
            return metadata
        }
        return fallback.isEmpty ? "Sem título" : fallback
    }

    // MARK: - Proteção dos dados (detecção e snapshots)

    /// O decoder tolerante nunca lança: um campo com tipo errado (ex.:
    /// `"books"` virando objeto) viraria lista vazia em silêncio e o próximo
    /// save sobrescreveria. Compara as contagens do JSON bruto com o que foi
    /// decodificado; divergência = perda silenciosa, tratar como corrupção.
    static func silentLossDetected(rawData: Data, decoded: LibraryData) -> Bool {
        guard let raw = try? JSONSerialization.jsonObject(with: rawData),
              let root = raw as? [String: Any] else {
            return true
        }
        func countMismatch(_ key: String, decodedCount: Int, expectsArray: Bool) -> Bool {
            guard let value = root[key] else { return decodedCount != 0 }
            if expectsArray, let array = value as? [Any] {
                return array.count != decodedCount
            }
            if !expectsArray, let dict = value as? [String: Any] {
                return dict.count != decodedCount
            }
            // Tipo errado (ex.: "books" como objeto): o decoder usou o padrão.
            return true
        }
        return countMismatch("books", decodedCount: decoded.books.count, expectsArray: true)
            || countMismatch("flashcards", decodedCount: decoded.flashcards.count, expectsArray: true)
            || countMismatch("activity", decodedCount: decoded.activity.count, expectsArray: false)
    }

    /// Nome do snapshot diário dos dados: `library-AAAA-MM-DD.json`.
    static func snapshotFileName(dayKey: String) -> String {
        "library-\(dayKey).json"
    }

    /// Quais snapshots diários apagar para manter só os `keep` mais recentes.
    /// Nomes fora do padrão são ignorados (nunca apagados por esta regra).
    static func snapshotFilesToDelete(fileNames: [String], keep: Int = 14) -> [String] {
        let snapshots = fileNames.filter { name in
            guard name.hasPrefix("library-"), name.hasSuffix(".json") else { return false }
            let day = name.dropFirst("library-".count).dropLast(".json".count)
            let parts = day.split(separator: "-")
            return parts.count == 3
                && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
                && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
        }
        // "AAAA-MM-DD" ordena como texto na mesma ordem das datas.
        return Array(snapshots.sorted().dropLast(max(0, keep)))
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

    /// Tempo ativo acumulado num tick do foco. O trecho entre ticks só soma
    /// se houve entrada do usuário nos últimos `thresholdSeconds` (mesmo
    /// limiar dos minutos de leitura, padrão 120s); ocioso além disso não
    /// acumula nada.
    /// Tick absurdo (relógio pulando, timer coalescido por muito tempo) é
    /// limitado a 65s para não creditar um salto inteiro de uma vez.
    static func pomodoroActiveSeconds(previous: Double,
                                      tickSeconds: Double,
                                      idleSeconds: Double,
                                      thresholdSeconds: Double = 120) -> Double {
        let base = previous.isFinite ? max(0, previous) : 0
        guard idleSeconds.isFinite, idleSeconds <= thresholdSeconds,
              tickSeconds.isFinite, tickSeconds > 0 else { return base }
        return base + min(tickSeconds, 65)
    }

    /// Minutos inteiros creditáveis a partir do tempo ativo acumulado,
    /// nunca acima da sessão de foco.
    static func pomodoroActiveCreditMinutes(activeSeconds: Double,
                                            sessionMinutes: Int) -> Int {
        let session = min(max(0, sessionMinutes), 1_000_000)
        guard activeSeconds.isFinite, activeSeconds > 0 else { return 0 }
        return min(session, Int(activeSeconds / 60))
    }

    /// Minutos creditáveis de uma fase de foco, nos dois modos dos Ajustes:
    /// exigindo atividade, só os minutos inteiros com entrada recente;
    /// desligado, o tempo decorrido da sessão (comportamento original).
    static func pomodoroCreditMinutes(requireActivity: Bool,
                                      activeSeconds: Double,
                                      sessionMinutes: Int,
                                      remainingSeconds: Int) -> Int {
        if requireActivity {
            return pomodoroActiveCreditMinutes(activeSeconds: activeSeconds,
                                               sessionMinutes: sessionMinutes)
        }
        return pomodoroElapsedCredit(sessionMinutes: sessionMinutes,
                                     remainingSeconds: remainingSeconds)
    }

    /// Ao salvar ajustes, só reinicia o relógio se a fase ainda não começou;
    /// no meio de uma sessão (rodando ou pausada) o restante é preservado.
    static func pomodoroShouldResetOnConfigure(isRunning: Bool,
                                               remainingSeconds: Int,
                                               oldFullSeconds: Int) -> Bool {
        !isRunning && remainingSeconds == oldFullSeconds
    }

    // MARK: - Entrada tolerante e validação na hora (Postel)
    //
    // O app arruma a entrada em vez de exigir o formato exato: "p. 12",
    // " 12 ", "12/300", "20 páginas" e "30 min" valem. Fora do intervalo,
    // limita ao extremo e avisa (`.clamped`), em vez de recusar em silêncio
    // ou só reclamar ao salvar. Sem número nenhum, `.invalid`.

    enum TolerantNumberResult: Equatable {
        /// Valor aceito como digitado (já dentro do intervalo).
        case value(Int)
        /// Valor fora do intervalo, limitado ao extremo mais próximo.
        /// `requested` é o que a pessoa digitou, para a mensagem poder dizer.
        case clamped(Int, requested: Int)
        /// Nenhum número reconhecível no texto.
        case invalid

        /// O número final a usar, se houver.
        var resolvedValue: Int? {
            switch self {
            case .value(let value): return value
            case .clamped(let value, _): return value
            case .invalid: return nil
            }
        }
    }

    /// Lê o primeiro número do texto e limita ao intervalo. Aceita sinal
    /// negativo, separador de milhar ("1.000"), decimal com vírgula ou ponto
    /// ("12,5" vira 12: página/meta é inteiro, trunca) e texto ao redor.
    /// Número absurdo é limitado antes de qualquer conta (sem overflow).
    static func parseTolerantInteger(_ text: String,
                                     range: ClosedRange<Int>) -> TolerantNumberResult {
        let characters = Array(text)
        var index = 0
        var negative = false
        // Procura o primeiro dígito; um "-" colado nele é o sinal.
        while index < characters.count, !characters[index].isNumber {
            if characters[index] == "-",
               index + 1 < characters.count, characters[index + 1].isNumber {
                negative = true
            } else if !characters[index].isWhitespace {
                negative = false
            }
            index += 1
        }
        guard index < characters.count else { return .invalid }

        var token = ""
        while index < characters.count,
              characters[index].isNumber || characters[index] == "."
                || characters[index] == "," {
            token.append(characters[index])
            index += 1
        }
        // Pontuação solta no fim ("12." de fim de frase) não é decimal.
        while token.last == "." || token.last == "," {
            token.removeLast()
        }
        guard let magnitude = tolerantMagnitude(token) else { return .invalid }
        let requested = negative ? -magnitude : magnitude
        if requested < range.lowerBound {
            return .clamped(range.lowerBound, requested: requested)
        }
        if requested > range.upperBound {
            return .clamped(range.upperBound, requested: requested)
        }
        return .value(requested)
    }

    /// Magnitude de um token como "12", "1.000" (milhar) ou "12,5" (decimal).
    /// Teto de 1 bilhão: acima disso o clamp do intervalo decide, sem overflow.
    private static func tolerantMagnitude(_ token: String) -> Int? {
        let cap = 1_000_000_000
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        // "1.000" / "12.345.678": grupos de 3 depois do primeiro = milhar.
        if parts.count > 1,
           parts.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isNumber) }),
           parts[0].allSatisfy(\.isNumber), !parts[0].isEmpty {
            let digits = parts.joined()
            if digits.count > 10 { return cap }
            return min(cap, Int(digits) ?? cap)
        }
        let normalized = token.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value >= 0 else {
            return nil
        }
        // Teto antes de converter: Int(Double enorme) estoura e derruba o app.
        if value >= Double(cap) { return cap }
        return Int(value)
    }

    /// Ir para página/seção: devolve o número (base 1) já limitado ao total.
    static func parsePageInput(_ text: String,
                               totalPages: Int) -> TolerantNumberResult {
        parseTolerantInteger(text, range: 1...max(1, totalPages))
    }

    /// Título renomeado arrumado: espaços e quebras repetidas viram um
    /// espaço só e as pontas são aparadas. Vazio continua vazio (a tela
    /// avisa na hora e não deixa salvar).
    static func cleanedTitle(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - Progresso visível (ilusão do trabalho + espera com prazo)

    /// Fração da importação já concluída, 0...1, sem dividir por zero.
    static func importProgressFraction(completed: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    /// Rótulo da etapa atual da importação: arquivo N de M, nome e quantos
    /// faltam depois dele. Prazo honesto: conta arquivos, não inventa tempo.
    static func importProgressLabel(current: Int, total: Int,
                                    fileName: String) -> String {
        let safeTotal = max(1, total)
        let safeCurrent = min(max(1, current), safeTotal)
        let remaining = safeTotal - safeCurrent
        var label = "Lendo arquivo \(safeCurrent) de \(safeTotal): \(fileName)"
        if remaining > 0 {
            label += remaining == 1
                ? " • falta 1 arquivo"
                : " • faltam \(remaining) arquivos"
        }
        return label
    }

    /// Rótulo da busca em andamento: mostra o que já achou, em vez de só
    /// girar. O total final só existe quando a busca termina.
    static func searchProgressLabel(found: Int) -> String {
        switch found {
        case ..<1: return "Buscando…"
        case 1: return "Buscando… 1 resultado até agora"
        default: return "Buscando… \(found) resultados até agora"
        }
    }

    // MARK: - Texto selecionado no PDF

    /// Limpa o texto vindo da seleção do PDFKit para virar flashcard legível:
    /// junta palavra hifenizada no fim da linha ("infor-\nmação" → "informação"),
    /// colapsa quebras/espaços e apara as pontas.
    /// Hifenização tipográfica: letra + hífen + quebra + letra minúscula.
    /// Compilada uma vez só, não a cada seleção no PDF.
    private static let hyphenationRegex =
        try? NSRegularExpression(pattern: #"(\p{L})-\n(\p{Ll})"#)

    static func normalizeSelectedText(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n")
        // Não mexe em hífen de verdade seguido de maiúscula ou número.
        if let regex = hyphenationRegex {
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
