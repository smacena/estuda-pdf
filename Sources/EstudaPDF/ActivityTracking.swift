import Foundation
import CoreGraphics
import os

/// Ociosidade de entrada do usuário, num lugar só (leitura e Pomodoro).
enum UserInputActivity {
    private static let logger = Logger(subsystem: "com.sandro.estudapdf",
                                       category: "atividade")
    private static var loggedFailure = false

    /// Tipos de evento que contam como "o usuário está aqui". Não usamos
    /// `kCGAnyInputEventType` (~0): em Swift, `CGEventType(rawValue: UInt32.max)`
    /// é um inicializador falível de enum e pode devolver `nil` para um valor
    /// fora dos casos conhecidos — o que faria a ociosidade virar infinita e
    /// os minutos nunca subirem. Consultar os tipos concretos e pegar o
    /// menor tempo é equivalente para este uso e não tem esse risco.
    private static let eventTypes: [CGEventType] = [
        .keyDown, .flagsChanged,
        .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .scrollWheel
    ]

    /// Segundos desde a última entrada (teclado/mouse/trackpad) na sessão.
    /// Se a consulta falhar (nenhum valor finito), devolve 0: na dúvida,
    /// conta o minuto — o risco maior é a meta nunca subir por uma falha
    /// silenciosa da API, não creditar um minuto a mais.
    static func secondsSinceLastInput() -> Double {
        let smallest = eventTypes
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                           eventType: $0) }
            .filter { $0.isFinite }
            .min()
        guard let smallest else {
            if !loggedFailure {
                loggedFailure = true
                logger.error("secondsSinceLastEventType sem valor finito; tratando como atividade recente")
            }
            return 0
        }
        return max(0, smallest)
    }
}
