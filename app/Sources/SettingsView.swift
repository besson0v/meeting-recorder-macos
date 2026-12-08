import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var recorder: RecorderModel
    @AppStorage(TranscriptionLanguage.preferenceKey) private var language = TranscriptionLanguage.russian
    @State private var editingMemoPrompt = false
    @State private var editingShortcut = false
    @State private var shortcutChoice: RecorderShortcut?
    @State private var error: String?

    var body: some View {
        Form {
            Section("Запись") {
                LabeledContent("Микрофон", value: "Системный по умолчанию")
                LabeledContent("Звук встречи", value: "Системный аудиовыход")
                LabeledContent("Старт и остановка") {
                    Button(recorder.shortcut.label) { shortcutChoice = nil; editingShortcut = true }
                }
                if let message = recorder.shortcutError { Text(message).foregroundStyle(.red) }
            }
            Section("Расшифровка") {
                Picker("Язык по умолчанию", selection: $language) {
                    ForEach(TranscriptionLanguage.allCases) { Text($0.title).tag($0) }
                }
                Text("Язык отдельной встречи можно выбрать в её опциях расшифровки.").font(.caption)
                DetailedModelSetup()
            }
            Section("Мемо") {
                Button("Общий промпт и язык мемо…") { editingMemoPrompt = true }
            }
            Section("Хранение") {
                LabeledContent("Выбранная папка") { Text(recorder.preferredFolder.path).textSelection(.enabled) }
                if recorder.activeFolder != recorder.preferredFolder {
                    LabeledContent("Фактическая папка") { Text(recorder.activeFolder.path).textSelection(.enabled) }
                }
                if let warning = recorder.storageWarning { Text(warning).foregroundStyle(.orange) }
                HStack {
                    Button("Открыть в Finder") { NSWorkspace.shared.activateFileViewerSelecting([recorder.activeFolder]) }
                    Button("Изменить папку") { chooseFolder() }.disabled(recorder.storageBusy)
                }
                if !recorder.pendingFallback.isEmpty {
                    Button("Перенести встречи из стандартной папки") { askFallback() }.disabled(recorder.storageBusy)
                }
                if recorder.isMigrating { ProgressView("Копирование и проверка журнала") }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 445)
        .padding()
        .onAppear { recorder.refreshStorage() }
        .sheet(isPresented: $editingMemoPrompt) { MemoPromptEditor(directory: nil) }
        .sheet(isPresented: $editingShortcut) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Нажмите новое сочетание").font(.headline)
                ShortcutEntry { shortcutChoice = $0 }.frame(height: 1)
                Text(shortcutChoice?.label ?? recorder.shortcut.label).font(.title2)
                if let message = recorder.shortcutError { Text(message).foregroundStyle(.red) }
                HStack {
                    Button("Отмена", role: .cancel) { editingShortcut = false }
                    Spacer()
                    Button("Сохранить") {
                        guard let value = shortcutChoice else { return }
                        recorder.installShortcut(value)
                        if recorder.shortcutError == nil { editingShortcut = false }
                    }.disabled(shortcutChoice == nil)
                }
            }.padding(20).frame(width: 340)
        }
    }

    private func chooseFolder() {
        guard recorder.confirmMemoExit() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = "Перенести журнал?"
        alert.informativeText = "Копия будет проверена перед переключением на «\(target.path)». Текущая папка сохранится как резерв."
        alert.addButton(withTitle: "Перенести")
        alert.addButton(withTitle: "Отмена")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do { try await recorder.migrateStorage(to: target); error = nil }
            catch { self.error = error.localizedDescription }
        }
    }

    private func askFallback() {
        let alert = NSAlert()
        alert.messageText = "Перенести встречи из стандартной папки?"
        alert.informativeText = "Записей: \(recorder.pendingFallback.count)."
        alert.addButton(withTitle: "Перенести")
        alert.addButton(withTitle: "Позже")
        if alert.runModal() == .alertFirstButtonReturn {
            Task {
                do { try await recorder.transferFallback(); error = nil }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}

struct DetailedModelSetup: View {
    @EnvironmentObject private var recorder: RecorderModel

    var body: some View {
        if let progress = recorder.modelDownloadProgress {
            ProgressView(value: progress) {
                Text(progress >= 1 ? "Проверяем контрольную сумму модели…" : "Скачивается Whisper Large v3")
            }
        } else if recorder.detailedModelAvailable {
            Label("Large v3 установлена", systemImage: "checkmark.circle")
        } else {
            Button("Скачать Large v3 · 2,9 ГиБ", systemImage: "arrow.down.circle") {
                recorder.downloadDetailedModel()
            }
            Text("Для загрузки нужен интернет. Затем модель работает офлайн.").font(.caption)
            if let message = recorder.modelDownloadError { Text(message).foregroundStyle(.red) }
        }
    }
}
