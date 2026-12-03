import SwiftUI

struct JournalView: View {
    @EnvironmentObject private var recorder: RecorderModel
    @State private var query = ""
    @State private var selection: Meeting.ID?

    private var filtered: [Meeting] {
        guard !query.isEmpty else { return recorder.meetings }
        return recorder.meetings.filter { meeting in
            meeting.title.localizedCaseInsensitiveContains(query) ||
            meeting.transcript.localizedCaseInsensitiveContains(query) ||
            meeting.tags.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationSplitView {
            List {
                Section("Журнал") {
                    Label("Все встречи", systemImage: "tray.full")
                    Label("Расшифровываются", systemImage: "waveform.badge.magnifyingglass")
                }
                Section("Категории") {
                    Label("SAP", systemImage: "folder")
                    Label("Проекты", systemImage: "folder")
                    Label("Без категории", systemImage: "folder")
                }
            }
            .navigationTitle("Встречи")
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } content: {
            List(filtered, selection: $selection) { meeting in
                MeetingRow(meeting: meeting)
                    .tag(meeting.id)
            }
            .searchable(text: $query, prompt: "Название, текст или тег")
            .navigationTitle("Журнал")
            .navigationSplitViewColumnWidth(min: 280, ideal: 340)
        } detail: {
            if let id = selection ?? recorder.selectedMeetingID,
               let meeting = recorder.meetings.first(where: { $0.id == id }) {
                MeetingDetail(meeting: meeting, progress: recorder.transcriptionProgress)
            } else {
                ContentUnavailableView("Выберите встречу", systemImage: "text.bubble", description: Text("Здесь появятся расшифровка, теги и мемо."))
            }
        }
        .onAppear { selection = recorder.selectedMeetingID ?? recorder.meetings.first?.id }
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meeting.title).font(.headline).lineLimit(1)
            HStack {
                Text(meeting.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                Text("·")
                Text(meeting.duration.clockText).monospacedDigit()
                Spacer()
                Label(meeting.status.rawValue, systemImage: meeting.status == .ready ? "checkmark.circle.fill" : "waveform")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(meeting.status == .ready ? .green : .orange)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
    }
}

private struct MeetingDetail: View {
    let meeting: Meeting
    let progress: Double
    @StateObject private var playback = MeetingPlaybackModel()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(meeting.title).font(.largeTitle.weight(.semibold))
                    Text("\(meeting.date.formatted(date: .long, time: .shortened)) · \(meeting.duration.clockText)")
                        .foregroundStyle(.secondary).monospacedDigit()
                    HStack {
                        Label(meeting.category, systemImage: "folder")
                        ForEach(meeting.tags, id: \.self) { Text("#\($0)").foregroundStyle(.indigo) }
                    }.font(.callout)
                }

                if let directory = meeting.recordingDirectory {
                    MeetingPlayer(playback: playback, directory: directory, duration: meeting.duration)
                }

                if meeting.status == .processing {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Label("Локальная расшифровка", systemImage: "waveform"); Spacer(); Text(progress, format: .percent) }
                        ProgressView(value: progress)
                    }
                    .padding(14)
                    .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }

                if meeting.status == .failed {
                    Label("Расшифровка не завершена. Аудиозапись сохранена.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }

                GroupBox("Расшифровка") {
                    Text(meeting.transcript)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }

                GroupBox("Мемо") {
                    Text(meeting.memo.isEmpty ? "Мемо ещё не добавлено." : meeting.memo)
                        .foregroundStyle(meeting.memo.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .toolbar {
            Button("Добавить мемо", systemImage: "doc.badge.plus") { }
            Button("Экспорт Markdown", systemImage: "square.and.arrow.up") { }
        }
    }
}

private struct MeetingPlayer: View {
    @ObservedObject var playback: MeetingPlaybackModel
    let directory: URL
    let duration: TimeInterval

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    playback.toggle(directory: directory)
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .help(playback.isPlaying ? "Пауза" : "Воспроизвести встречу")

                Slider(value: Binding(
                    get: { playback.position },
                    set: { playback.seek(to: $0) }
                ), in: 0...max(duration, 1))

                Text("\(playback.position.shortClock) / \(duration.shortClock)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 92, alignment: .trailing)
            }
            HStack {
                Label("Единая запись", systemImage: "waveform")
                Spacer()
                Text("Микрофон + системный звук")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .onDisappear { playback.stop() }
    }
}

private extension TimeInterval {
    var shortClock: String {
        let value = max(0, Int(self))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, (value % 3600) / 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}
