import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var pomodoro: PomodoroModel
    @Environment(\.dismiss) var dismiss

    @State private var dailyPageGoal: Int = 10
    @State private var dailyMinuteGoal: Int = 30
    @State private var focusMinutes: Int = 25
    @State private var breakMinutes: Int = 5
    @State private var requireActivity: Bool = true
    @State private var idleThresholdSeconds: Int = 120
    // Texto digitado de cada número: aceita formato tolerante ("20 páginas",
    // "30 min") e valida na hora, sem esperar o Salvar para reclamar.
    @State private var dailyPageGoalText = "10"
    @State private var dailyMinuteGoalText = "30"
    @State private var focusMinutesText = "25"
    @State private var breakMinutesText = "5"

    /// Valor final de um campo: o digitado (limitado ao intervalo) ou,
    /// se não houver número, o valor atual do stepper.
    private func resolved(_ text: String, range: ClosedRange<Int>,
                          fallback: Int) -> Int {
        StudyLogic.parseTolerantInteger(text, range: range).resolvedValue
            ?? fallback
    }

    private var hasInvalidField: Bool {
        [(dailyPageGoalText, 1...200), (dailyMinuteGoalText, 5...600),
         (focusMinutesText, 5...120), (breakMinutesText, 1...60)]
            .contains {
                StudyLogic.parseTolerantInteger($0.0, range: $0.1) == .invalid
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Ajustes")
                .font(.title2.weight(.bold))

            Form {
                Section("Meta diária") {
                    NumberSettingRow(label: "Páginas/seções por dia",
                                     value: $dailyPageGoal,
                                     text: $dailyPageGoalText,
                                     range: 1...200, step: 1)
                    NumberSettingRow(label: "Minutos por dia",
                                     value: $dailyMinuteGoal,
                                     text: $dailyMinuteGoalText,
                                     range: 5...600, step: 5)
                }

                Section("Pomodoro") {
                    NumberSettingRow(label: "Foco (min)",
                                     value: $focusMinutes,
                                     text: $focusMinutesText,
                                     range: 5...120, step: 5)
                    NumberSettingRow(label: "Pausa (min)",
                                     value: $breakMinutes,
                                     text: $breakMinutesText,
                                     range: 1...60, step: 1)
                }

                Section("Contagem de minutos") {
                    Toggle("Exigir atividade para contar minutos",
                           isOn: $requireActivity)
                    Text("Ligado: minutos de leitura e do Pomodoro só contam com uso recente de teclado ou mouse. Desligado: contam com o app aberto, como antes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Sem atividade por", selection: $idleThresholdSeconds) {
                        Text("1 minuto").tag(60)
                        Text("2 minutos").tag(120)
                        Text("5 minutos").tag(300)
                    }
                    .disabled(!requireActivity)
                }
            }
            .formStyle(.grouped)

            HStack {
                if hasInvalidField {
                    Text("Corrija o campo em vermelho para salvar.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("Cancelar") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Salvar") {
                    let pages = resolved(dailyPageGoalText, range: 1...200,
                                         fallback: dailyPageGoal)
                    let minutes = resolved(dailyMinuteGoalText, range: 5...600,
                                           fallback: dailyMinuteGoal)
                    let focus = resolved(focusMinutesText, range: 5...120,
                                         fallback: focusMinutes)
                    let pause = resolved(breakMinutesText, range: 1...60,
                                         fallback: breakMinutes)
                    store.updateSettings(AppSettings(
                        dailyPageGoal: pages,
                        dailyMinuteGoal: minutes,
                        focusMinutes: focus,
                        breakMinutes: pause,
                        requireActivityForMinutes: requireActivity,
                        idleThresholdSeconds: idleThresholdSeconds
                    ))
                    pomodoro.configure(focusMinutes: focus,
                                       breakMinutes: pause,
                                       requireActivity: requireActivity,
                                       idleThresholdSeconds: idleThresholdSeconds)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(hasInvalidField)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            let settings = store.data.settings
            dailyPageGoal = settings.dailyPageGoal
            dailyMinuteGoal = settings.dailyMinuteGoal
            focusMinutes = settings.focusMinutes
            breakMinutes = settings.breakMinutes
            dailyPageGoalText = "\(settings.dailyPageGoal)"
            dailyMinuteGoalText = "\(settings.dailyMinuteGoal)"
            focusMinutesText = "\(settings.focusMinutes)"
            breakMinutesText = "\(settings.breakMinutes)"
            requireActivity = settings.requireActivityForMinutes
            // Limiar fora das opções do picker (JSON editado): volta ao padrão.
            idleThresholdSeconds = [60, 120, 300].contains(settings.idleThresholdSeconds)
                ? settings.idleThresholdSeconds : 120
        }
    }
}

/// Linha de número dos Ajustes: campo de texto tolerante + stepper.
/// Digitar "20 páginas" vale; fora do intervalo, avisa na hora qual valor
/// vai ser usado; sem número, marca em vermelho e o Salvar desliga.
private struct NumberSettingRow: View {
    let label: String
    @Binding var value: Int
    @Binding var text: String
    let range: ClosedRange<Int>
    let step: Int

    private var result: StudyLogic.TolerantNumberResult {
        StudyLogic.parseTolerantInteger(text, range: range)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(label)
                Spacer()
                TextField(label, text: $text)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 76)
                    .onSubmit {
                        if let resolved = result.resolvedValue {
                            value = resolved
                            text = "\(resolved)"
                        }
                    }
                Stepper(label, value: Binding(
                    get: { value },
                    set: { newValue in
                        value = newValue
                        text = "\(newValue)"
                    }
                ), in: range, step: step)
                .labelsHidden()
            }
            switch result {
            case .invalid:
                Text("Digite um número de \(range.lowerBound) a \(range.upperBound).")
                    .font(.caption)
                    .foregroundStyle(.red)
            case .clamped(let limited, let requested):
                Text("Você pediu \(requested): vou usar \(limited) (limite de \(range.lowerBound) a \(range.upperBound)).")
                    .font(.caption)
                    .foregroundStyle(.orange)
            case .value:
                EmptyView()
            }
        }
    }
}
