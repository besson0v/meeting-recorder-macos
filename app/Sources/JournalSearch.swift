import Foundation

struct JournalHit: Identifiable, Equatable {
    enum Source: Equatable {
        case title, category, tag, memo, transcript(TranscriptionMode, TranscriptEdition, Int)

        var label: String {
            switch self {
            case .title: "В названии"
            case .category: "В категории"
            case .tag: "В метках"
            case .memo: "В мемо"
            case .transcript: "В расшифровке"
            }
        }
    }

    let id: Int
    let source: Source
    let range: NSRange
}

enum JournalDateFilter: String, CaseIterable, Identifiable {
    case all = "Любая дата", today = "Сегодня", week = "Последние 7 дней",
         month = "Этот месяц", custom = "Диапазон"
    var id: Self { self }

    func includes(_ date: Date, from: Date, through: Date, now: Date = .now, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        switch self {
        case .all: return true
        case .today: return day == today
        case .week: return day <= today && day >= (calendar.date(byAdding: .day, value: -6, to: today) ?? today)
        case .month: return calendar.isDate(date, equalTo: now, toGranularity: .month)
        case .custom: return day >= calendar.startOfDay(for: min(from, through)) &&
                             day <= calendar.startOfDay(for: max(from, through))
        }
    }
}

enum JournalSearch {
    static func hits(_ query: String, in meeting: Meeting, category: String) -> [JournalHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var result: [JournalHit] = []
        func add(_ text: String, _ source: JournalHit.Source, search: String = needle) {
            for range in ranges(search, in: text) {
                result.append(JournalHit(id: result.count, source: source, range: range))
            }
        }
        let tags = meeting.tags.joined(separator: " ")
        if needle.hasPrefix("#") {
            add(tags, .tag, search: String(needle.dropFirst()))
            return result
        }
        add(meeting.title, .title)
        add(category, .category)
        add(tags, .tag)
        add(meeting.memo, .memo)
        for mode in TranscriptionMode.allCases {
            let revisions = meeting.revisions(mode)
            for edition in TranscriptEdition.allCases {
                if let value = revisions[edition] {
                    for (index, paragraph) in value.components(separatedBy: "\n\n").enumerated() {
                        add(paragraph, .transcript(mode, edition, index))
                    }
                }
            }
        }
        return result
    }

    private static func ranges(_ needle: String, in text: String) -> [NSRange] {
        guard !needle.isEmpty else { return [] }
        let text = text as NSString
        var ranges: [NSRange] = []
        var offset = 0
        while offset < text.length {
            let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive],
                                   range: NSRange(location: offset, length: text.length - offset))
            guard range.location != NSNotFound else { break }
            ranges.append(range)
            offset = NSMaxRange(range)
        }
        return ranges
    }
}
