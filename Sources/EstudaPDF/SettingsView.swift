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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Ajustes")
                .font(.title2.weight(.bold))

            Form {
                Section("Meta diária") {
                    Stepper("Páginas/seções por dia: \(dailyPageGoal)",
                            value: $dailyPageGoal, in: 1...200)
                    Stepper("Minutos por dia: \(dailyMinuteGoal)",
                            value: $dailyMinuteGoal, in: 5...600, step: 5)
                }

                Section("Pomodoro") {
                    Stepper("Foco: \(focusMinutes) min",
                            value: $focusMinutes, in: 5...120, step: 5)
                    Stepper("Pausa: \(breakMinutes) min",
                            value: $breakMinutes, in: 1...60)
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
                Spacer()
                Button("Cancelar") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Salvar") {
                    store.updateSettings(AppSettings(
                        dailyPageGoal: dailyPageGoal,
                        dailyMinuteGoal: dailyMinuteGoal,
                        focusMinutes: focusMinutes,
                        breakMinutes: breakMinutes,
                        requireActivityForMinutes: requireActivity,
                        idleThresholdSeconds: idleThresholdSeconds
                    ))
                    pomodoro.configure(focusMinutes: focusMinutes,
                                       breakMinutes: breakMinutes,
                                       requireActivity: requireActivity,
                                       idleThresholdSeconds: idleThresholdSeconds)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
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
            requireActivity = settings.requireActivityForMinutes
            // Limiar fora das opções do picker (JSON editado): volta ao padrão.
            idleThresholdSeconds = [60, 120, 300].contains(settings.idleThresholdSeconds)
                ? settings.idleThresholdSeconds : 120
        }
    }
}
