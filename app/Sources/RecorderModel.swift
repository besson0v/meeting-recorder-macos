@preconcurrency import AVFoundation
import AppKit
import Foundation
import UserNotifications
import Darwin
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
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var categories: [JournalCategory] = []
    @Published private(set) var isImporting = false
    @Published var selectedMeetingID: Meeting.ID?
    @Published private(set) var fastErrors: [Meeting.ID: String] = [:]
    @Published private(set) var detailedErrors: [Meeting.ID: String] = [:]

    private var timer: Timer?
    private var startedAt: Date?
    private var pausedAt: Date?
    private var pausedDuration: TimeInterval = 0
    private var meetingDirectory: URL?
    private var meetingID: UUID?
    private let capture = AudioCaptureService()
    private let transcription = TranscriptionService()
    struct Job: Identifiable, Equatable {
        let meetingID: UUID
        let directory: URL
        let mode: TranscriptionMode
        let language: TranscriptionLanguage
        var id: UUID { meetingID }
    }
    @Published private(set) var queue: [Job] = []
    @Published private(set) var active: Job?
    @Published private(set) var progress = 0.0
    @Published private(set) var stopping = false
    @Published private(set) var preferredFolder: URL
    @Published private(set) var activeFolder: URL
    @Published private(set) var pendingFallback: [UUID] = []
    @Published private(set) var isMigrating = false
    @Published var storageWarning: String?
    @Published var editGuard: UUID?
    @Published var requestedMode: TranscriptionMode?
    @Published var journalRequest = UUID()
    var finishMemoEdit: ((Bool) -> Bool)?
    var memoHasChanges: (() -> Bool)?
    private lazy var hotKey = RecorderHotKey { [weak self] in self?.toggleRecording() }
    @Published private(set) var shortcut = RecorderShortcut.load()
    @Published private(set) var shortcutError: String?

    func installShortcut(_ value: RecorderShortcut? = nil) {
        let candidate = value ?? shortcut
        guard hotKey.register(candidate) else {
            shortcutError = "Сочетание \(candidate.label) недоступно. Выберите другое."
            return
        }
        if let data = try? JSONEncoder().encode(candidate) { UserDefaults.standard.set(data, forKey: RecorderShortcut.preference) }
        shortcut = candidate
        shortcutError = nil
    }

    func confirmMemoExit() -> Bool {
        guard let finishMemoEdit else { return true }
        if memoHasChanges?() == false { return finishMemoEdit(false) }
        let alert = NSAlert()
        alert.messageText = "Сохранить изменения?"
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Не сохранять")
        alert.addButton(withTitle: "Продолжить редактирование").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return finishMemoEdit(true)
        case .alertSecondButtonReturn: return finishMemoEdit(false)
        default: return false
        }
    }

    func showNotification(_ id: UUID, mode: TranscriptionMode) {
        guard confirmMemoExit() else { return }
        reload()
        selectedMeetingID = id
        requestedMode = mode
        journalRequest = UUID()
    }

    private var jobTask: Task<Void, Never>?
    private let managedStorage: Bool
    private let standardFolder: URL
    private let preferences: UserDefaults
    private let rootOverride: URL?
    private var recordingsRoot: URL { rootOverride ?? JournalStorage.meetings(in: activeFolder) }
    private var categoryFile: URL {
        recordingsRoot.deletingLastPathComponent().appendingPathComponent("categories.json")
    }
    var storageBusy: Bool { isStarting || isRecording || isImporting || isMigrating || active != nil || !queue.isEmpty }

    init(recordingsRoot: URL? = nil, standardFolder: URL = JournalStorage.standard, preferences: UserDefaults = .standard) {
        self.standardFolder = standardFolder
        self.preferences = preferences
        rootOverride = recordingsRoot
        managedStorage = recordingsRoot == nil
        let preferred = preferences.string(forKey: JournalStorage.folderKey)
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? standardFolder
        let initialFolder = recordingsRoot?.deletingLastPathComponent() ?? preferred
        preferredFolder = initialFolder
        activeFolder = initialFolder
        if managedStorage { refreshStorage() }
        else { reload() }
        capture.onLevels = { [weak self] microphone, system in
            Task { @MainActor in
                self?.microphoneLevel = microphone
                self?.systemAudioLevel = system
            }
        }
    }

    func bootstrapStorage() async {
        guard managedStorage, !preferences.bool(forKey: JournalStorage.migratedKey),
              !isMigrating, !isRecording, !isStarting else { return }
        isMigrating = true
        defer { isMigrating = false }
        do {
            let target = preferredFolder
            try await Task.detached(priority: .utility) {
                try JournalStorage.merge(sources: JournalStorage.legacy, into: target)
            }.value
            preferences.set(true, forKey: JournalStorage.migratedKey)
            isMigrating = false
            refreshStorage()
            reload()
        } catch {
            storageWarning = "Перенос прежних журналов: \(error.localizedDescription)"
        }
    }

    func refreshStorage() {
        guard managedStorage, !storageBusy else { return }
        let canUsePreferred = preferredFolder == standardFolder || JournalStorage.available(preferredFolder)
        let preferredReady = canUsePreferred && (try? JournalStorage.ensure(preferredFolder)) != nil
        let target = preferredReady ? preferredFolder : standardFolder
        activeFolder = target
        if !preferredReady {
            storageWarning = "Папка «\(preferredFolder.path)» недоступна. Запись будет сохранена в «\(standardFolder.path)»."
        } else if preferences.bool(forKey: JournalStorage.migratedKey) {
            storageWarning = nil
        }
        reload()
        if preferredReady, target != standardFolder {
            let existing = Set(JournalStorage.directories(in: recordingsRoot).map(\.lastPathComponent))
            pendingFallback = JournalStorage.directories(in: JournalStorage.meetings(in: standardFolder))
                .filter { !existing.contains($0.lastPathComponent) && MeetingMetadata.load(in: $0)?.fallback == true }
                .compactMap { UUID(uuidString: $0.lastPathComponent) }
        } else { pendingFallback = [] }
    }

    func migrateStorage(to target: URL) async throws {
        guard !storageBusy else { throw JournalStorage.Failure.busy }
        let source = recordingsRoot
        guard target.standardizedFileURL != activeFolder.standardizedFileURL else { return }
        isMigrating = true
        defer { isMigrating = false }
        try await Task.detached(priority: .utility) { try JournalStorage.merge(sources: [source], into: target) }.value
        preferredFolder = target
        activeFolder = target
        preferences.set(target.path, forKey: JournalStorage.folderKey)
        reload()
    }

    func transferFallback() async throws {
        guard !storageBusy, activeFolder == preferredFolder else { throw JournalStorage.Failure.busy }
        let ids = Set(pendingFallback)
        guard !ids.isEmpty else { return }
        let target = preferredFolder
        let fallbackRoot = JournalStorage.meetings(in: standardFolder)
        isMigrating = true
        defer { isMigrating = false }
        try await Task.detached(priority: .utility) {
            try JournalStorage.merge(sources: [fallbackRoot], into: target, only: ids)
        }.value
        pendingFallback = []
        reload()
    }

    func reload() {
        categories = JournalMetadata.read([JournalCategory].self, from: categoryFile) ?? []
        meetings = loadMeetings()
    }

    private func metadata(_ meeting: Meeting, in directory: URL) -> MeetingMetadata {
        MeetingMetadata.load(in: directory) ?? MeetingMetadata(title: meeting.title, date: meeting.date,
            tags: meeting.tags, categoryID: meeting.categoryID, memo: meeting.memo)
    }

    private func changeMetadata(id: UUID, _ change: (inout MeetingMetadata) -> Void) throws {
        guard let index = meetings.firstIndex(where: { $0.id == id }),
              let directory = meetings[index].recordingDirectory else { return }
        var value = metadata(meetings[index], in: directory)
        change(&value)
        try value.save(in: directory)
        meetings[index].title = value.title
        meetings[index].tags = value.tags
        meetings[index].categoryID = value.categoryID
        meetings[index].memo = value.memo
        meetings[index].language = value.language
        meetings[index].protectedAudio = value.protectedAudio ?? false
    }

    func setLanguage(_ language: TranscriptionLanguage, id: UUID) throws {
        try changeMetadata(id: id) { $0.language = language }
    }

    func protectAudio(_ protected: Bool, id: UUID) throws {
        try changeMetadata(id: id) { $0.protectedAudio = protected }
    }

    func saveMemo(_ plainText: String, id: UUID) throws {
        try changeMetadata(id: id) { $0.memo = plainText }
    }

    func saveTranscript(_ text: String, mode: TranscriptionMode, id: UUID) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptionError.resultMissing
        }
        guard let index = meetings.firstIndex(where: { $0.id == id }),
              let directory = meetings[index].recordingDirectory else { return }
        var revisions = TranscriptRevisions.load(mode, in: directory)
        revisions.edited = text
        try revisions.save(mode, in: directory)
        updateResult(index, mode, revisions)
    }

    private func updateResult(_ index: Int, _ mode: TranscriptionMode, _ revisions: TranscriptRevisions) {
        if mode == .fast {
            meetings[index].fastVersions = revisions
            meetings[index].transcript = revisions.edited ?? revisions.current ?? ""
        } else {
            meetings[index].detailedVersions = revisions
            meetings[index].detailedTranscript = revisions.edited ?? revisions.current
        }
        meetings[index].status = .ready
    }

    func remove(_ id: UUID, audioOnly: Bool, permanently: Bool) throws {
        guard let meeting = meetings.first(where: { $0.id == id }), let directory = meeting.recordingDirectory else { return }
        guard active?.meetingID != id, !queue.contains(where: { $0.meetingID == id }) else { throw JournalStorage.Failure.busy }
        var lease = open(directory.appendingPathComponent(".transcription-lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lease >= 0 else { throw JournalStorage.Failure.busy }
        defer { if lease >= 0 { close(lease) } }
        guard flock(lease, LOCK_EX | LOCK_NB) == 0 else { throw JournalStorage.Failure.busy }
        if audioOnly {
            try changeMetadata(id: id) { $0.duration = meeting.duration }
        }
        let files = audioOnly ? Self.audioFiles(in: directory) : [directory]
        for file in files {
            if permanently { try FileManager.default.removeItem(at: file) }
            else { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
        }
        close(lease)
        lease = -1
        if audioOnly {
            try changeMetadata(id: id) {
                $0.audioRemoved = true
                $0.duration = meeting.duration
            }
        }
        reload()
    }

    static func audioFiles(in directory: URL) -> [URL] {
        let names = Set(["microphone.caf", "microphone.m4a", "system-audio.caf", "system-audio.m4a",
                         "microphone-clean.caf", MeetingAudioFiles.importedFilename])
        return ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { names.contains($0.lastPathComponent) }
    }

    func toggleRecording() {
        guard !isStarting, !isMigrating else { return }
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
        refreshStorage()
        isStarting = true
        captureError = nil
        defer { isStarting = false }
        let id = UUID()
        if managedStorage {
            do { try JournalStorage.ensure(activeFolder) }
            catch {
                activeFolder = standardFolder
                storageWarning = "Запись сохраняется в «\(activeFolder.path)»."
                reload()
                do { try JournalStorage.ensure(activeFolder) }
                catch { captureError = error.localizedDescription; return }
            }
        }
        let directory = recordingsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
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
        RecorderNotifications.post("Запись началась", body: storageWarning ?? "Микрофон и системный звук")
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
        isStarting = true
        defer { isStarting = false }
        isRecording = false
        isPaused = false
        let audioError = await capture.stop()
        let date = startedAt ?? .now
        let title = date.formatted(.dateTime.day().month(.wide).hour().minute())
        let meeting = Meeting(
            id: meetingID ?? UUID(),
            title: title,
            date: date,
            duration: meetingDirectory.flatMap(MeetingAudioTransfer.duration) ?? elapsed,
            categoryID: nil,
            tags: [],
            status: .empty,
            transcript: "",
            memo: "",
            recordingDirectory: meetingDirectory
        )
        meetings.insert(meeting, at: 0)
        selectedMeetingID = meeting.id
        elapsed = 0
        startedAt = nil
        pausedAt = nil
        pausedDuration = 0
        microphoneLevel = 0
        systemAudioLevel = 0
        let completedDirectory = meetingDirectory
        meetingDirectory = nil
        meetingID = nil
        if let audioError {
            captureError = audioError.localizedDescription
        }
        if let completedDirectory {
            do {
                var value = MeetingMetadata(title: title, date: date)
                value.fallback = activeFolder == standardFolder && preferredFolder != activeFolder
                try value.save(in: completedDirectory)
            } catch { captureError = error.localizedDescription }
        }
    }

    func saveMeeting(id: UUID, title: String, tags: String, categoryID: UUID?) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw JournalMetadata.Failure.emptyName }
        let category = categories.first(where: { $0.id == categoryID })?.id
        try changeMetadata(id: id) {
            $0.title = title
            $0.tags = JournalMetadata.tags(tags)
            $0.categoryID = category
        }
    }

    func saveCategory(id: UUID, name: String, parentID: UUID?) throws {
        var next = categories
        try next.update(id: id, name: name, parentID: parentID)
        try JournalMetadata.write(next, to: categoryFile)
        categories = next
    }

    func removeCategory(id: UUID) throws {
        var next = categories
        try next.removeCategory(id: id)
        try JournalMetadata.write(next, to: categoryFile)
        categories = next
        for index in meetings.indices where meetings[index].categoryID == id {
            meetings[index].categoryID = nil
        }
    }

    func importAudio(from source: URL) async throws {
        guard !isImporting, !isMigrating else { return }
        refreshStorage()
        isImporting = true
        defer { isImporting = false }
        let id = UUID()
        let root = recordingsRoot
        let loaded = try await Task.detached(priority: .utility) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            return try MeetingAudioTransfer.importAudio(from: source, into: root, id: id)
        }.value
        let meeting = Meeting(id: id, title: loaded.metadata.title, date: loaded.metadata.date,
                              duration: loaded.duration, categoryID: nil, tags: [],
                              status: .empty, transcript: "",
                              memo: "", recordingDirectory: loaded.directory)
        meetings.append(meeting)
        meetings.sort { $0.date > $1.date }
        selectedMeetingID = id
        if activeFolder == standardFolder && preferredFolder != activeFolder {
            try changeMetadata(id: id) { $0.fallback = true }
        }
    }

    @Published private(set) var modelDownloadProgress: Double?
    @Published private(set) var modelDownloadError: String?

    var detailedModelAvailable: Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        return WhisperModelStore.detailedModel(in: resources.appendingPathComponent("Whisper")) != nil
    }

    func downloadDetailedModel() {
        guard modelDownloadProgress == nil, !detailedModelAvailable else { return }
        modelDownloadProgress = 0
        modelDownloadError = nil
        Task { [self] in
            defer { modelDownloadProgress = nil }
            do {
                try await WhisperModelStore.download { [weak self] progress in
                    Task { @MainActor in
                        if let self, let previous = self.modelDownloadProgress, progress > previous {
                            self.modelDownloadProgress = progress
                        }
                    }
                }
            } catch {
                modelDownloadError = error.localizedDescription
            }
        }
    }

    func runTranscription(id: UUID, mode: TranscriptionMode) {
        guard !isMigrating, active?.meetingID != id, !queue.contains(where: { $0.meetingID == id }),
              let meeting = meetings.first(where: { $0.id == id }), meeting.hasAudio,
              let directory = meeting.recordingDirectory else { return }
        if mode == .detailed, Bundle.main.bundleIdentifier != nil, !detailedModelAvailable {
            detailedErrors[id] = WhisperModelStore.Failure.missing.localizedDescription
            return
        }
        fastErrors[id] = nil
        detailedErrors[id] = nil
        let fallback = UserDefaults.standard.string(forKey: TranscriptionLanguage.preferenceKey)
        let language = meeting.language ?? fallback.flatMap(TranscriptionLanguage.init(rawValue:)) ?? .russian
        let job = Job(meetingID: id, directory: directory, mode: mode, language: language)
        do {
            let fd = open(directory.appendingPathComponent(".transcription-lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { throw JournalStorage.Failure.busy }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw JournalStorage.Failure.busy }
            try Data().write(to: marker(for: job), options: .atomic)
            for other in TranscriptionMode.allCases where other != mode {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(".processing-\(other.rawValue)"))
            }
            queue.append(job)
        } catch {
            if mode == .fast { fastErrors[id] = error.localizedDescription }
            else { detailedErrors[id] = error.localizedDescription }
            return
        }
        startNext()
    }

    func cancelTranscription(id: UUID) {
        if let job = queue.first(where: { $0.meetingID == id }) {
            try? FileManager.default.removeItem(at: marker(for: job))
            queue.removeAll { $0.meetingID == id }
        }
        if active?.meetingID == id {
            stopping = true
            jobTask?.cancel()
        }
    }

    private func marker(for job: Job) -> URL {
        job.directory.appendingPathComponent(".processing-\(job.mode.rawValue)")
    }

    private func startNext() {
        guard active == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        active = job
        progress = 0
        jobTask = Task { [weak self] in await self?.execute(job) }
    }

    private func execute(_ job: Job) async {
        defer {
            active = nil
            stopping = false
            jobTask = nil
            startNext()
        }
        let lease = open(job.directory.appendingPathComponent(".transcription-lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        defer { if lease >= 0 { close(lease) } }
        let marker = marker(for: job)
        do {
            guard lease >= 0, flock(lease, LOCK_EX | LOCK_NB) == 0 else { throw JournalStorage.Failure.busy }
            defer { try? FileManager.default.removeItem(at: marker) }
            try Task.checkCancellation()
            let text = try await transcription.transcribe(directory: job.directory, mode: job.mode,
                                                         language: job.language, persistResult: false) { [weak self] value in
                Task { @MainActor in
                    if self?.active == job { self?.progress = value }
                }
            }
            try Task.checkCancellation()
            var revisions = TranscriptRevisions.load(job.mode, in: job.directory)
            revisions.accept(text)
            try revisions.save(job.mode, in: job.directory)
            if let index = meetings.firstIndex(where: { $0.id == job.meetingID }) {
                updateResult(index, job.mode, revisions)
                RecorderNotifications.post("Расшифровка готова", body: meetings[index].title, job: job)
            }
        } catch {
            if Task.isCancelled { return }
            if job.mode == .fast { fastErrors[job.meetingID] = error.localizedDescription }
            else { detailedErrors[job.meetingID] = error.localizedDescription }
            if let index = meetings.firstIndex(where: { $0.id == job.meetingID }),
               meetings[index].status != .ready { meetings[index].status = .failed }
        }
    }

    private func loadMeetings() -> [Meeting] {
        JournalStorage.directories(in: recordingsRoot).compactMap { directory -> Meeting? in
            guard let id = UUID(uuidString: directory.lastPathComponent) else { return nil }
            let metadata = MeetingMetadata.load(in: directory)
            let duration = MeetingAudioTransfer.duration(in: directory)
            let fast = TranscriptRevisions.load(.fast, in: directory)
            let detailed = TranscriptRevisions.load(.detailed, in: directory)
            let date = metadata?.date ?? (try? directory.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            let marker = TranscriptionMode.allCases.contains {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent(".processing-\($0.rawValue)").path)
            }
            var processingElsewhere = false
            if marker {
                let fd = open(directory.appendingPathComponent(".transcription-lock").path, O_RDONLY)
                if fd >= 0 {
                    processingElsewhere = flock(fd, LOCK_EX | LOCK_NB) != 0
                    close(fd)
                }
            }
            let status: Meeting.MeetingStatus = marker ? (processingElsewhere ? .processing : .interrupted) :
                (fast.preferred != nil || detailed.preferred != nil ? .ready : (duration == nil ? .failed : .empty))
            return Meeting(id: id, title: metadata?.title ?? date.formatted(.dateTime.day().month(.wide).hour().minute()),
                           date: date, duration: duration ?? metadata?.duration ?? 0,
                           categoryID: categories.first(where: { $0.id == metadata?.categoryID })?.id,
                           tags: metadata?.tags ?? [], status: status, transcript: fast.edited ?? fast.current ?? "",
                           detailedTranscript: detailed.edited ?? detailed.current, memo: metadata?.memo ?? "",
                           recordingDirectory: directory, hasAudio: duration != nil,
                           audioRemoved: metadata?.audioRemoved ?? false, protectedAudio: metadata?.protectedAudio ?? false, language: metadata?.language,
                           fastVersions: fast, detailedVersions: detailed)
        }.sorted { $0.date > $1.date }
    }
}
