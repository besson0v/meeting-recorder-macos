import Foundation

enum TranscriptEdition: String, CaseIterable, Identifiable {
    case edited, current, previous
    var id: Self { self }
    var label: String {
        switch self {
        case .edited: "Вычитанная"
        case .current: "Текущая"
        case .previous: "Предыдущая"
        }
    }
}

struct TranscriptRevisions: Codable, Hashable {
    var current: String?
    var previous: String?
    var edited: String?

    subscript(edition: TranscriptEdition) -> String? {
        switch edition {
        case .edited: edited
        case .current: current
        case .previous: previous
        }
    }

    var preferred: TranscriptEdition? {
        TranscriptEdition.allCases.first { self[$0] != nil }
    }

    private static func url(_ mode: TranscriptionMode, _ directory: URL) -> URL {
        directory.appendingPathComponent("revisions\(mode.fileSuffix).json")
    }

    static func load(_ mode: TranscriptionMode, in directory: URL) -> Self {
        if let stored = JournalMetadata.read(Self.self, from: url(mode, directory)) { return stored }
        let text = try? String(contentsOf: mode.transcriptURL(in: directory), encoding: .utf8)
        return Self(current: text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? text : nil)
    }

    func save(_ mode: TranscriptionMode, in directory: URL) throws {
        try JournalMetadata.write(self, to: Self.url(mode, directory))
    }

    mutating func accept(_ text: String) {
        previous = current
        current = text
    }
}
