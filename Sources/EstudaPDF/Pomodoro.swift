import SwiftUI
import AppKit

final class PomodoroModel: ObservableObject {
    /// Fase definida em StudyLogic (decisão pura, testável sem UI).
    typealias Phase = PomodoroPhase

    @Published var phase: Phase = .focus
    @Published var remainingSeconds: Int = 25 * 60
    @Published var isRunning = false
    @Published var completedCycles = 0

    private(set) var focusMinutes = 25
    private(set) var breakMinutes = 5
    /// Duração capturada no início da fase de foco atual, para o crédito ser o da sessão.
    private var sessionFocusMinutes = 25

    /// Chamado quando um ciclo de foco termina, com os minutos estudados.
    var onFocusCompleted: ((Int) -> Void)?

    private var timer: Timer?
    /// Instante em que a fase atual termina (relógio de parede). O tempo
    /// restante é derivado dele, então sleep do Mac e coalescência de
    /// timers não atrasam o Pomodoro.
    private var endDate: Date?

    /// Duração total da fase atual, para a barra de progresso do cartão.
    var phaseTotalSeconds: Int {
        StudyLogic.pomodoroPhaseSeconds(phase: phase,
                                        focusMinutes: focusMinutes,
                                        breakMinutes: breakMinutes)
    }

    var formattedTime: String {
        String(format: "%02d:%02d", remainingSeconds / 60, remainingSeconds % 60)
    }

    func configure(focusMinutes: Int, breakMinutes: Int) {
        let oldFull = (phase == .focus ? self.focusMinutes : self.breakMinutes) * 60
        let shouldReset = StudyLogic.pomodoroShouldResetOnConfigure(
            isRunning: isRunning,
            remainingSeconds: remainingSeconds,
            oldFullSeconds: oldFull
        )
        self.focusMinutes = max(1, focusMinutes)
        self.breakMinutes = max(1, breakMinutes)
        // Só reinicia o relógio se a fase ainda não começou; no meio de uma
        // sessão (rodando ou pausada), o tempo restante é preservado.
        if shouldReset {
            remainingSeconds = (phase == .focus ? self.focusMinutes : self.breakMinutes) * 60
            if phase == .focus { sessionFocusMinutes = self.focusMinutes }
        }
    }

    func toggle() {
        isRunning ? pause() : start()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        endDate = Date().addingTimeInterval(TimeInterval(remainingSeconds))
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func pause() {
        syncRemaining()
        isRunning = false
        endDate = nil
        timer?.invalidate()
        timer = nil
    }

    /// Recalcula o restante a partir do relógio de parede.
    private func syncRemaining() {
        guard let endDate else { return }
        remainingSeconds = max(0, Int(ceil(endDate.timeIntervalSinceNow)))
    }

    func reset() {
        pause()
        phase = .focus
        sessionFocusMinutes = focusMinutes
        remainingSeconds = focusMinutes * 60
    }

    func skip() {
        syncRemaining()
        finishPhase(countFocus: false)
    }

    /// Credita o foco decorrido ao encerrar o app no meio da sessão.
    /// Idempotente: depois de creditar, a sessão volta ao tempo cheio.
    func creditElapsedOnTerminate() {
        guard phase == .focus else { return }
        syncRemaining()
        let elapsed = StudyLogic.pomodoroElapsedCredit(
            sessionMinutes: sessionFocusMinutes,
            remainingSeconds: remainingSeconds
        )
        if elapsed > 0 {
            onFocusCompleted?(elapsed)
        }
        remainingSeconds = sessionFocusMinutes * 60
        endDate = nil
    }

    private func tick() {
        syncRemaining()
        if remainingSeconds == 0 {
            finishPhase(countFocus: true)
        }
    }

    private func finishPhase(countFocus: Bool) {
        NSSound(named: NSSound.Name("Glass"))?.play()
        switch phase {
        case .focus:
            if countFocus {
                completedCycles += 1
                onFocusCompleted?(sessionFocusMinutes)
            } else {
                // Pular no meio credita os minutos inteiros já estudados.
                let elapsed = StudyLogic.pomodoroElapsedCredit(
                    sessionMinutes: sessionFocusMinutes,
                    remainingSeconds: remainingSeconds
                )
                if elapsed > 0 { onFocusCompleted?(elapsed) }
            }
            phase = .breakTime
            remainingSeconds = breakMinutes * 60
        case .breakTime:
            phase = .focus
            sessionFocusMinutes = focusMinutes
            remainingSeconds = focusMinutes * 60
        }
        // Se estava rodando, a próxima fase já começa a contar; se estava
        // pausado, fica esperando o play com o tempo cheio da fase.
        endDate = isRunning ? Date().addingTimeInterval(TimeInterval(remainingSeconds)) : nil
    }
}

struct PomodoroView: View {
    @EnvironmentObject var pomodoro: PomodoroModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: pomodoro.phase == .focus ? "timer" : "cup.and.saucer.fill")
                    .foregroundStyle(Theme.orange)
                Text("Pomodoro")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(pomodoro.phase.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }

            Text(pomodoro.formattedTime)
                .font(.system(size: 36, weight: .bold).monospacedDigit())

            ThinProgressBar(
                fraction: 1 - Double(pomodoro.remainingSeconds)
                    / Double(pomodoro.phaseTotalSeconds),
                height: 5
            )

            HStack(spacing: 12) {
                Image(systemName: pomodoro.isRunning ? "pause.fill" : "play.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(pomodoro.phase == .focus ? "Sessão de foco" : "Hora da pausa")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    pomodoro.skip()
                } label: {
                    Image(systemName: "forward.fill")
                }
                .help("Pular para a próxima fase")
                .accessibilityLabel("Pular para a próxima fase")

                Button {
                    pomodoro.reset()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .help("Reiniciar")
                .accessibilityLabel("Reiniciar Pomodoro")

                Button {
                    pomodoro.toggle()
                } label: {
                    Image(systemName: pomodoro.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Theme.orangeDark, in: Circle())
                        .shadow(color: Theme.orange.opacity(0.45),
                                radius: 5, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .help(pomodoro.isRunning ? "Pausar" : "Iniciar")
                .accessibilityLabel(pomodoro.isRunning ? "Pausar Pomodoro" : "Iniciar Pomodoro")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)

            if pomodoro.completedCycles > 0 {
                Text("\(pomodoro.completedCycles) ciclo(s) de foco concluído(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .estudaCard(cornerRadius: 16)
    }
}
