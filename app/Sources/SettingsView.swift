import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var recorder: RecorderModel
    @AppStorage("audioRetentionDays") private var retentionDays = 30
    @AppStorage("launchAtLogin") private var launchAtLogin = false

    var body: some View {
        Form {
            Section("Запись") {
                LabeledContent("Микрофон", value: "Системный по умолчанию")
                LabeledContent("Звук встречи", value: "Системный аудиовыход")
            }
            Section("Хранение") {
                Stepper("Хранить аудио \(retentionDays) дней", value: $retentionDays, in: 1...365)
                Text("Расшифровки и мемо хранятся до ручного удаления.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Приложение") {
                Toggle("Запускать при входе", isOn: $launchAtLogin)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 360)
        .padding()
    }
}
