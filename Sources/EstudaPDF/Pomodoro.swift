import SwiftUI
import AppKit
import AVFoundation

/// Sinos do Pomodoro, sintetizados na hora (o macOS não tem um som de sino
/// entre os sons do sistema), com harmônicos e decaimento de sino de mesa:
/// fim do foco = duas badaladas graves (hora da pausa); fim da pausa =
/// três badaladas agudas (hora de voltar).
enum PomodoroBell {
    private static var engine: AVAudioEngine?
    private static var player: AVAudioPlayerNode?

    static func ring(strikes: Int, fundamental: Double) {
        let sampleRate = 44_100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                         channels: 1) else { return }
        // Badaladas espaçadas de 0,45 s, com cauda de decaimento.
        let duration = 0.45 * Double(max(1, strikes)) + 1.2
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: frameCount),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frameCount
        // Parciais típicos de sino (fundamental + inarmônicos) e pesos.
        let partials: [(ratio: Double, weight: Double)] =
            [(1.0, 1.0), (2.76, 0.55), (5.40, 0.28), (8.93, 0.12)]
                for strike in 0..<max(1, strikes) {
            let strikeStart = 0.45 * Double(strike)
            let startFrame = Int(strikeStart * sampleRate)
            for frame in startFrame..<Int(frameCount) {
                let t = Double(frame - startFrame) / sampleRate
                let envelope = exp(-3.2 * t)
                var sample = 0.0
                for partial in partials {
                    sample += partial.weight
                        * sin(2 * Double.pi * fundamental * partial.ratio * t)
                }
                channel[frame] += Float(0.32 * envelope * sample)
            }
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            // Sem áudio disponível: volta ao som do sistema.
            NSSound(named: NSSound.Name("Glass"))?.play()
            return
        }
        // Retém até terminar de tocar; se outro sino ainda estiver tocando,
        // para o anterior antes de substituir.
        self.engine?.stop()
        self.engine = engine
        self.player = player
        player.scheduleBuffer(buffer, at: nil, options: []) {
            DispatchQueue.main.async {
                if self.player === player {
                    self.engine?.stop()
                    self.engine = nil
                    self.player = nil
                }
            }
        }
        player.play()
    }
}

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
    /// Total da fase atual capturado no início dela (mudar ajustes no meio
    /// não dessincroniza a barra de progresso).
    private var currentPhaseTotalSeconds = 25 * 60
    private var sleepObserver: NSObjectProtocol?
    /// Tempo de foco com atividade recente do usuário. Só os minutos
    /// inteiros daqui são creditados na meta (com a exigência de atividade
    /// ligada nos Ajustes; desligada, credita o tempo decorrido).
    private var activeFocusSeconds = 0.0
    /// Ajustes de atividade (mesmos da leitura), vindos de `configure`.
    private var requireActivity = true
    private var idleThresholdSeconds = 120
    /// Minutos já creditados nesta fase (pausa credita sem dobrar ao retomar).
    private var creditedFocusMinutes = 0
    private var lastTickDate: Date?

    /// Acumula o trecho desde o último tick se houve entrada recente.
    private func accumulateActiveFocus() {
        let now = Date()
        defer { lastTickDate = now }
        guard isRunning, phase == .focus, let lastTickDate else { return }
        activeFocusSeconds = StudyLogic.pomodoroActiveSeconds(
            previous: activeFocusSeconds,
            tickSeconds: now.timeIntervalSince(lastTickDate),
            idleSeconds: UserInputActivity.secondsSinceLastInput(),
            thresholdSeconds: Double(idleThresholdSeconds))
    }

    /// Credita os minutos ainda não creditados: com atividade exigida, só
    /// os minutos ativos; desligada, o tempo decorrido da sessão. Com
    /// `final`, zera o acumulado para a próxima fase começar limpa.
    private func creditActiveFocus(final: Bool) {
        accumulateActiveFocus()
        if !requireActivity {
            // O decorrido sai do relógio de parede, não dos ticks.
            syncRemaining()
        }
        let total = StudyLogic.pomodoroCreditMinutes(
            requireActivity: requireActivity,
            activeSeconds: activeFocusSeconds,
            sessionMinutes: sessionFocusMinutes,
            remainingSeconds: remainingSeconds)
        if total > creditedFocusMinutes {
            onFocusCompleted?(total - creditedFocusMinutes)
            creditedFocusMinutes = total
        }
        if final {
            activeFocusSeconds = 0
            creditedFocusMinutes = 0
        }
    }

    /// Chamado quando um ciclo de foco termina, com os minutos estudados.
    var onFocusCompleted: ((Int) -> Void)?

    private var timer: Timer?
    /// Instante em que a fase atual termina (relógio de parede). O tempo
    /// restante é derivado dele, então sleep do Mac e coalescência de
    /// timers não atrasam o Pomodoro.
    private var endDate: Date?

    /// Duração total da fase atual, para a barra de progresso do cartão.
    var phaseTotalSeconds: Int {
        max(1, currentPhaseTotalSeconds)
    }

    init() {
        // Fechar a tampa não é estudar: pausa ao dormir, sem creditar o
        // tempo de sleep nem disparar a fase seguinte ao acordar.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.pause()
        }
    }

    var formattedTime: String {
        String(format: "%02d:%02d", remainingSeconds / 60, remainingSeconds % 60)
    }

    func configure(focusMinutes: Int, breakMinutes: Int,
                   requireActivity: Bool = true,
                   idleThresholdSeconds: Int = 120) {
        self.requireActivity = requireActivity
        self.idleThresholdSeconds = min(3600, max(30, idleThresholdSeconds))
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
            currentPhaseTotalSeconds = remainingSeconds
            if phase == .focus {
                sessionFocusMinutes = self.focusMinutes
                activeFocusSeconds = 0
                creditedFocusMinutes = 0
            }
        }
    }

    func toggle() {
        isRunning ? pause() : start()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastTickDate = Date()
        endDate = Date().addingTimeInterval(TimeInterval(remainingSeconds))
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func pause() {
        // Pausar (inclusive ao dormir) credita os minutos inteiros já
        // acumulados/decorridos, sem dobrar quando retomar.
        if phase == .focus { creditActiveFocus(final: false) }
        syncRemaining()
        isRunning = false
        lastTickDate = nil
        endDate = nil
        timer?.invalidate()
        timer = nil
    }

    /// Recalcula o restante a partir do relógio de parede.
    private func syncRemaining() {
        guard let endDate else { return }
        // Clamp ao total da fase: relógio do sistema voltando não infla o
        // restante; só publica quando o segundo exibido muda (o tick é 0,5s).
        let newValue = min(phaseTotalSeconds,
                           max(0, Int(ceil(endDate.timeIntervalSinceNow))))
        if newValue != remainingSeconds {
            remainingSeconds = newValue
        }
    }

    func reset() {
        // Reiniciar credita o foco já acumulado/decorrido, como pular/encerrar.
        if phase == .focus {
            syncRemaining()
            creditActiveFocus(final: true)
        }
        pause()
        phase = .focus
        sessionFocusMinutes = focusMinutes
        remainingSeconds = focusMinutes * 60
        currentPhaseTotalSeconds = remainingSeconds
    }

    func skip() {
        syncRemaining()
        finishPhase(countFocus: false, naturalEnd: false)
    }

    /// Credita o foco decorrido ao encerrar o app no meio da sessão.
    /// Idempotente: depois de creditar, a sessão volta ao tempo cheio.
    func creditElapsedOnTerminate() {
        guard phase == .focus else { return }
        syncRemaining()
        creditActiveFocus(final: true)
        remainingSeconds = sessionFocusMinutes * 60
        endDate = nil
    }

    private func tick() {
        accumulateActiveFocus()
        syncRemaining()
        if remainingSeconds == 0 {
            finishPhase(countFocus: true, naturalEnd: true)
        }
    }

    private func finishPhase(countFocus: Bool, naturalEnd: Bool) {
        // Sino só no término natural; pular manualmente não toca.
        // O crédito segue os Ajustes de atividade, igual aos minutos de
        // leitura: exigindo atividade, sair do computador não infla a meta.
        if naturalEnd {
            // Fim do foco: duas badaladas graves. Fim da pausa (voltar):
            // três badaladas agudas, para distinguir sem olhar a tela.
            if phase == .focus {
                PomodoroBell.ring(strikes: 2, fundamental: 660)
            } else {
                PomodoroBell.ring(strikes: 3, fundamental: 1_100)
            }
        }
        switch phase {
        case .focus:
            if countFocus { completedCycles += 1 }
            // Término natural e pular creditam igual.
            creditActiveFocus(final: true)
            phase = .breakTime
            remainingSeconds = breakMinutes * 60
        case .breakTime:
            phase = .focus
            sessionFocusMinutes = focusMinutes
            activeFocusSeconds = 0
            creditedFocusMinutes = 0
            remainingSeconds = focusMinutes * 60
        }
        lastTickDate = isRunning ? Date() : nil
        currentPhaseTotalSeconds = remainingSeconds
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
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            ThinProgressBar(
                fraction: 1 - Double(pomodoro.remainingSeconds)
                    / Double(pomodoro.phaseTotalSeconds),
                height: 5
            )

            HStack(spacing: 10) {
                Text(pomodoro.phase == .focus ? "Sessão de foco" : "Hora da pausa")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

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
                Text(pomodoro.completedCycles == 1 ? "1 ciclo de foco concluído nesta sessão" : "\(pomodoro.completedCycles) ciclos de foco concluídos nesta sessão")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .estudaCard(cornerRadius: 16)
    }
}
