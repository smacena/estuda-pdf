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
/// - **De novo**: volta na mesma sessão (intervalo 0), `repetitions` zera,
///   facilidade cai 0,20 e conta um lapso se o cartão já tinha sido aprendido.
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

    /// Intervalo (em dias) que cada nota produziria, sem alterar o cartão.
    /// Zero significa "de novo nesta sessão".
    static func previewIntervalDays(card: Flashcard, grade: ReviewGrade) -> Int {
        switch grade {
        case .again:
            return 0
        case .hard:
            if card.repetitions == 0 { return 1 }
            return max(1, Int((Double(max(1, card.intervalDays)) * 1.2).rounded()))
        case .good:
            switch card.repetitions {
            case 0: return 1
            case 1: return 3
            default:
                return max(card.intervalDays + 1,
                           Int((Double(max(1, card.intervalDays)) * card.easeFactor).rounded()))
            }
        case .easy:
            switch card.repetitions {
            case 0: return 4
            case 1: return 7
            default:
                return max(card.intervalDays + 1,
                           Int((Double(max(1, card.intervalDays)) * card.easeFactor * 1.3).rounded()))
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

        switch grade {
        case .again:
            if card.repetitions > 0 || card.intervalDays > 0 {
                result.lapses += 1
            }
            result.repetitions = 0
            result.easeFactor = max(minimumEaseFactor, card.easeFactor - 0.20)
            result.intervalDays = 0
            result.dueDate = now
        case .hard:
            result.repetitions = card.repetitions + 1
            result.easeFactor = max(minimumEaseFactor, card.easeFactor - 0.15)
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        case .good:
            result.repetitions = card.repetitions + 1
            result.easeFactor = min(maximumEaseFactor, max(minimumEaseFactor, card.easeFactor))
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        case .easy:
            result.repetitions = card.repetitions + 1
            result.easeFactor = min(maximumEaseFactor, card.easeFactor + 0.15)
            result.intervalDays = interval
            result.dueDate = dueDate(intervalDays: interval, now: now, calendar: calendar)
        }
        return result
    }

    /// Vencimento no começo do dia alvo: cartão marcado para "amanhã" já
    /// aparece na fila ao abrir o app de manhã, sem depender da hora da revisão.
    static func dueDate(intervalDays: Int, now: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: max(0, intervalDays), to: start) ?? start
    }

    /// Cartão está vencido se vence até o fim do dia de hoje.
    static func isDue(_ card: Flashcard, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else {
            return card.dueDate <= now
        }
        return card.dueDate < tomorrow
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
        switch days {
        case 0: return "agora"
        case 1: return "1 dia"
        default: return "\(days) dias"
        }
    }
}
