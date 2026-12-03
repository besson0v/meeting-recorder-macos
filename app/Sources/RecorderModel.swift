import Foundation
import SwiftUI

@MainActor
final class RecorderModel: ObservableObject {
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var isStarting = false
    @Published var elapsed: TimeInterval = 0
    @Published var microphoneLevel: Float = 0
    @Published var systemAudioLevel: Float = 0
    @Published var captureError: String?
    @Published var meetings = Meeting.examples
    @Published var selectedMeetingID: Meeting.ID?
    @Published var transcriptionProgress: Double = 0.38

    private var timer: Timer?
    private var startedAt: Date?
    private var pausedAt: Date?
    private var pausedDuration: TimeInterval = 0
    private var meetingDirectory: URL?
    private var meetingID: UUID?
    private let capture = AudioCaptureService()
    private let transcription = TranscriptionService()

    init() {
        capture.onLevels = { [weak self] microphone, system in
            Task { @MainActor in
                self?.microphoneLevel = microphone
                self?.systemAudioLevel = system
            }
        }
    }

    func toggleRecording() {
        if isRecording {
            Task { await stopRecording() }
        } else {
            Task { await startRecording() }
        }
    }

    func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        if isPaused {
            pausedAt = .now
        } else if let pausedAt {
            pausedDuration += Date.now.timeIntervalSince(pausedAt)
            self.pausedAt = nil
        }
        capture.setPaused(isPaused)
    }

    private func startRecording() async {
        isStarting = true
        captureError = nil
        defer { isStarting = false }
        let id = UUID()
        let directory = Self.recordingsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try await capture.start(in: directory)
        } catch {
            captureError = error.localizedDescription
            return
        }
        meetingDirectory = directory
        meetingID = id
        startedAt = .now
        pausedAt = nil
        pausedDuration = 0
        elapsed = 0
        isRecording = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let startedAt = self.startedAt else { return }
                guard !self.isPaused else { return }
                self.elapsed = Date.now.timeIntervalSince(startedAt) - self.pausedDuration
            }
        }
    }

    private func stopRecording() async {
        timer?.invalidate()
        timer = nil
        isRecording = false
        isPaused = false
        await capture.stop()
        let meeting = Meeting(
            id: meetingID ?? UUID(),
            title: Date.now.formatted(.dateTime.day().month(.wide).hour().minute()),
            date: .now,
            duration: elapsed,
            category: "Без категории",
            tags: [],
            status: .processing,
            transcript: "Запись поставлена в очередь на локальную расшифровку.",
            memo: "",
            recordingDirectory: meetingDirectory
        )
        meetings.insert(meeting, at: 0)
        selectedMeetingID = meeting.id
        transcriptionProgress = 0
        elapsed = 0
        startedAt = nil
        pausedAt = nil
        pausedDuration = 0
        microphoneLevel = 0
        systemAudioLevel = 0
        let completedDirectory = meetingDirectory
        meetingDirectory = nil
        meetingID = nil
        if let completedDirectory {
            Task { await transcribeMeeting(id: meeting.id, directory: completedDirectory) }
        }
    }

    private func transcribeMeeting(id: UUID, directory: URL) async {
        do {
            let transcript = try await transcription.transcribe(directory: directory) { [weak self] progress in
                Task { @MainActor in self?.transcriptionProgress = progress }
            }
            guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
            meetings[index].transcript = transcript
            meetings[index].status = .ready
            transcriptionProgress = 1
        } catch {
            guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
            meetings[index].transcript = error.localizedDescription
            meetings[index].status = .failed
            captureError = error.localizedDescription
        }
    }

    private static var recordingsRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Recorder/Meetings", isDirectory: true)
    }
}
