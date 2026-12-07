import Foundation

struct Meeting: Identifiable, Hashable {
    let id: UUID
    var title: String
    var date: Date
    var duration: TimeInterval
    var categoryID: UUID?
    var tags: [String]
    var status: MeetingStatus
    var transcript: String
    var detailedTranscript: String? = nil
    var memo: String
    var recordingDirectory: URL?
    var hasAudio = true
    var audioRemoved = false
    var protectedAudio = false
    var language: TranscriptionLanguage?
    var fastVersions = TranscriptRevisions()
    var detailedVersions = TranscriptRevisions()

    func revisions(_ mode: TranscriptionMode) -> TranscriptRevisions {
        mode == .fast ? fastVersions : detailedVersions
    }

    enum MeetingStatus: String, Hashable {
        case ready = "Готово"
        case processing = "Расшифровка"
        case failed = "Ошибка"
        case empty = "Без расшифровки"
        case interrupted = "Обработка прервана"
    }


}

extension TimeInterval {
    var clockText: String {
        let seconds = Int(self)
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }
}
