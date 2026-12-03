import Foundation

struct Meeting: Identifiable, Hashable {
    let id: UUID
    var title: String
    var date: Date
    var duration: TimeInterval
    var category: String
    var tags: [String]
    var status: MeetingStatus
    var transcript: String
    var memo: String
    var recordingDirectory: URL?

    enum MeetingStatus: String, Hashable {
        case ready = "Готово"
        case processing = "Расшифровка"
        case failed = "Ошибка"
    }

    static let examples: [Meeting] = [
        Meeting(id: UUID(), title: "Встреча 3 декабря, 16:00", date: .now, duration: 2842, category: "SAP", tags: ["интеграция", "команда"], status: .processing, transcript: "Расшифровка появится здесь после обработки записи.", memo: "", recordingDirectory: nil),
        Meeting(id: UUID(), title: "Статус по проекту", date: .now.addingTimeInterval(-86_400), duration: 1937, category: "Проекты", tags: ["статус"], status: .ready, transcript: "Я: Давайте сверим текущий статус.\n\nСобеседник: Основной сценарий готов, осталась проверка интеграции.", memo: "Решили завершить проверку интеграции до пятницы.", recordingDirectory: nil)
    ]
}

extension TimeInterval {
    var clockText: String {
        let seconds = Int(self)
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }
}
