import Foundation

/// Nota dada pelo usuário ao revisar um flashcard.
enum ReviewGrade: String, Codable, CaseIterable, Identifiable {
    case again
    case hard
    case good
    case easy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .again: return "De novo"
        case .hard: return "Difícil"
        case .good: return "Bom"
        case .easy: return "Fácil"
        }
    }
}

/// Agendador de revisão espaçada estilo SM-2 simplificado.
///
/// Arquivo só-Foundation de propósito: a suíte em `Testes/` compila este
/// arquivo de verdade no Linux e cobre cada nota e a sequência de intervalos.
///
/// Regras:
/// - **De novo**: queda parcial — o intervalo cai para ~25% do anterior
///   (mínimo 1 dia; cartão novo/curto volta em 1 dia), sem zerar as
///   repetições, para Bom/Fácil seguintes crescerem a partir do valor
///   reduzido. Facilidade cai 0,20 e conta um lapso se já tinha sido aprendido.
/// - **Difícil**: intervalo curto (1 dia no cartão novo, depois ×1,2),
///   facilidade −0,15.
/// - **Bom**: 1 dia, 3 dias, depois intervalo × facilidade.
/// - **Fácil**: 4 dias, 7 dias, depois intervalo × facilidade × 1,3,
///   facilidade +0,15.
/// A facilidade (`easeFactor`) nunca cai abaixo de 1,3 nem passa de 3,0.
enum SpacedRepetition {
    static let minimumEaseFactor = 1.3
    static let maximumEaseFactor = 3.0
    static let defaultEaseFactor = 2.5
    /// Teto de intervalo (10 anos), o mesmo da sanitização ao carregar:
    /// cartão corrompido não pode gerar vencimento absurdo nem overflow.
    static let maximumIntervalDays = 3650

    private static func clampedEase(_ ease: Double) -> Double {
        ease.isFinite ? min(maximumEaseFactor, max(minimumEaseFactor, ease))
                      : defaultEaseFactor
    }

    private static func clampedInterval(_ days: Int) -> Int {
        min(maximumIntervalDays, max(0, days))
    }

    /// Intervalo (em dias) que cada nota produziria, sem alterar o cartão.
    static func previewIntervalDays(card: Flashcard, grade: ReviewGrade) -> Int {
        // Entradas saneadas: cartão vindo do disco sem passar pela
        // sanitização não pode quebrar as invariantes do agendador.
        let repetitions = max(0, card.repetitions)
        let interval = clampedInterval(card.intervalDays)
        let ease = clampedEase(card.easeFactor)
        switch grade {
        case .again:
            // Queda parcial: 25% do intervalo anterior, mínimo 1 dia.
            return clampedInterval(max(1, Int((Double(interval) * 0.25).rounded())))
        case .hard:
            if repetitions == 0 { return 1 }
            return clampedInterval(max(interval + 1, Int((Double(max(1, interval)) * 1.2).rounded())))
        case .good:
            switch repetitions {
            case 0: return 1
            // max(3, interval + 1): Fácil (4d) seguido de Bom não regride para 3d.
            case 1: return clampedInterval(max(3, interval + 1))
            default:
                return clampedInterval(max(interval + 1,
                                           Int((Double(max(1, interval)) * ease).rounded())))
            }
        case .easy:
            switch repetitions {
            case 0: return 4
            case 1: return clampedInterval(max(7, interval + 1))
            default:
                return clampedInterval(max(interval + 1,
                                           Int((Double(max(1, interval)) * ease * 1.3).rounded())))
            }
        }
    }

    /// Aplica a nota e devolve o cartão reagendado. Não altera o original.
    static func schedule(card: Flashcard,
                         grade: ReviewGrade,
                         now: Date = Date(),
                         calendar: Calendar = .current) -> Flashcard {
        var result = card
        let interval = previewIntervalDays(card: card, grade: grade)

        let ease = clampedEase(card.easeFactor)
        let repetitions = min(100_000, max(0, card.repetitions))
        result.lapses = min(100_000, max(0, card.lapses))
        switch grade {
        case .again:
            if repetitions > 0 {
                result.lapses = min(100_000, result.lapses + 1)
            }
            // Repetições preservadas: é o que faz Bom/Fácil crescerem a
            // partir do intervalo reduzido em vez de resetar para 1/3 dias.
            result.repetitions = repetitions
            result.easeFactor = max(minimumEaseFactor, ease - 0.20)
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        case .hard:
            result.repetitions = min(100_000, repetitions + 1)
            result.easeFactor = max(minimumEaseFactor, ease - 0.15)
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        case .good:
            result.repetitions = min(100_000, repetitions + 1)
            result.easeFactor = ease
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        case .easy:
            result.repetitions = min(100_000, repetitions + 1)
            result.easeFactor = min(maximumEaseFactor, ease + 0.15)
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        }
        return result
    }

    /// Vencimento no começo do dia alvo: cartão marcado para "amanhã" já
    /// aparece na fila ao abrir o app de manhã, sem depender da hora da revisão.
    static func dueDate(intervalDays: Int, now: Date, calendar: Calendar = .current) -> Date {
        // Normaliza o resultado com startOfDay: em dia de DST sem meia-noite,
        // somar dias a partir das 01:00 geraria vencimento às 01:00.
        guard let target = calendar.date(byAdding: .day, value: clampedInterval(intervalDays), to: now) else {
            return calendar.startOfDay(for: now)
        }
        return calendar.startOfDay(for: target)
    }

    /// Cartão está vencido se vence até o fim do dia de hoje.
    static func isDue(_ card: Flashcard, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: now) else {
            return card.dueDate <= now
        }
        // startOfDay do dia seguinte (não startOfDay + 1 dia): em DST sem
        // meia-noite, o segundo caminho adiantaria o vencimento em um dia.
        return card.dueDate < calendar.startOfDay(for: nextDay)
    }

    /// Fila de revisão de hoje: vencidos primeiro, desempate pela criação.
    static func dueCards(_ cards: [Flashcard],
                         now: Date = Date(),
                         calendar: Calendar = .current) -> [Flashcard] {
        cards
            .filter { isDue($0, now: now, calendar: calendar) }
            .sorted {
                if $0.dueDate != $1.dueDate { return $0.dueDate < $1.dueDate }
                return $0.createdAt < $1.createdAt
            }
    }

    /// Rótulo curto do próximo intervalo para os botões de nota.
    static func intervalLabel(days: Int) -> String {
        switch max(0, days) {
        case 0: return "agora"
        case 1: return "1 dia"
        default: return "\(days) dias"
        }
    }
}
