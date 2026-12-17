import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var pomodoro: PomodoroModel
    @Environment(\.dismiss) var dismiss

    @State private var dailyPageGoal: Int = 10
    @State private var dailyMinuteGoal: Int = 30
    @State private var focusMinutes: Int = 25
    @State private var breakMinutes: Int = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Ajustes")
                .font(.title2.weight(.bold))

            Form {
                Section("Meta diária") {
                    Stepper("Páginas por dia: \(dailyPageGoal)",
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
                        breakMinutes: breakMinutes
                    ))
                    pomodoro.configure(focusMinutes: focusMinutes,
                                       breakMinutes: breakMinutes)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear {
            let settings = store.data.settings
            dailyPageGoal = settings.dailyPageGoal
            dailyMinuteGoal = settings.dailyMinuteGoal
            focusMinutes = settings.focusMinutes
            breakMinutes = settings.breakMinutes
        }
    }
}
