import SwiftUI

struct RecorderPopover: View {
    @EnvironmentObject private var recorder: RecorderModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: recorder.isRecording ? "record.circle.fill" : "waveform.circle.fill")
                    .font(.title2)
                    .foregroundStyle(recorder.isRecording ? .red : .indigo)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recorder.isStarting ? "Запрашиваю доступ…" : recorder.isPaused ? "Запись на паузе" : recorder.isRecording ? "Идёт запись" : "Готов к записи")
                        .font(.headline)
                    Text(recorder.isRecording ? recorder.elapsed.clockText : "Микрофон и звук встречи")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Button(action: recorder.toggleRecording) {
                Label(recorder.isRecording ? "Завершить запись" : "Начать запись", systemImage: recorder.isRecording ? "stop.fill" : "record.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(recorder.isRecording ? .red : .indigo)
            .controlSize(.large)
            .keyboardShortcut(.space, modifiers: [.command, .shift])
            .disabled(recorder.isStarting)

            if recorder.isRecording {
                Button(action: recorder.togglePause) {
                    Label(recorder.isPaused ? "Продолжить" : "Пауза", systemImage: recorder.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)

                VStack(spacing: 8) {
                    SourceLevel(label: "Микрофон", systemImage: "mic.fill", level: recorder.microphoneLevel)
                    SourceLevel(label: "Звук встречи", systemImage: "speaker.wave.2.fill", level: recorder.systemAudioLevel)
                }
            }

            if let message = recorder.shortcutError {
                Text(message).font(.caption).foregroundStyle(.orange)
            }

            if let warning = recorder.storageWarning {
                Label(warning, systemImage: "folder.badge.questionmark").font(.caption).foregroundStyle(.orange)
            }

            if let error = recorder.captureError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(error)
                        .lineLimit(3)
                }
                .font(.caption)
                .foregroundStyle(.red)
            }

            if let job = recorder.active {
                VStack(alignment: .leading, spacing: 7) {
                    Text(recorder.meetings.first(where: { $0.id == job.meetingID })?.title ?? "Расшифровка")
                        .lineLimit(1)
                    ProgressView(value: recorder.progress)
                    Text(job.mode.label + " расшифровка").font(.caption).foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                Button("Открыть журнал") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "journal")
                    NSApp.activate()
                }
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .help("Настройки")
                Button {
                    if recorder.confirmMemoExit() { MeetingRecorderAppDelegate.requestFullTermination() }
                } label: {
                    Image(systemName: "power")
                }
                .help("Завершить Meeting Recorder")
                .accessibilityLabel("Завершить Meeting Recorder")
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}

private struct SourceLevel: View {
    let label: String
    let systemImage: String
    let level: Float

    var body: some View {
        HStack(spacing: 8) {
            Label(label, systemImage: systemImage)
                .frame(width: 125, alignment: .leading)
            ProgressView(value: Double(level))
                .tint(level > 0.08 ? .green : .secondary)
                .accessibilityValue(level > 0.08 ? "Есть сигнал" : "Тишина")
            Image(systemName: level > 0.08 ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(level > 0.08 ? .green : .secondary)
                .accessibilityLabel(level > 0.08 ? "Есть сигнал" : "Тишина")
        }
        .font(.caption)
    }
}
