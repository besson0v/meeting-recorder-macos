import Foundation

struct MeetingMetadata: Codable {
    var title: String
    var date: Date
    var tags: [String] = []
    var categoryID: UUID?
    var memo = ""
    var protectedAudio: Bool?
    var audioRemoved: Bool?
    var fallback: Bool?
    var duration: TimeInterval?
    var language: TranscriptionLanguage?

    static func load(in directory: URL) -> Self? {
        JournalMetadata.read(Self.self, from: directory.appendingPathComponent("meeting.json"))
    }

    func save(in directory: URL) throws {
        try JournalMetadata.write(self, to: directory.appendingPathComponent("meeting.json"))
    }
}

struct JournalCategory: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var parentID: UUID?
}

struct CategoryBranch: Identifiable {
    let category: JournalCategory
    let children: [Self]?
    var id: UUID { category.id }
}

enum JournalMetadata {
    enum Failure: LocalizedError {
        case emptyName, duplicateCategory, invalidParent, categoryHasChildren

        var errorDescription: String? {
            switch self {
            case .emptyName: "Введите название."
            case .duplicateCategory: "В этой папке уже есть категория с таким названием."
            case .invalidParent: "Выберите другую родительскую категорию."
            case .categoryHasChildren: "Сначала переместите или удалите вложенные категории."
            }
        }
    }

    static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func tags(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.components(separatedBy: CharacterSet(charactersIn: ",;").union(.newlines))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "#"))) }
            .filter { !$0.isEmpty && seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)).inserted }
    }
}

extension Array where Element == JournalCategory {
    func ancestry(of id: UUID?) -> [JournalCategory] {
        var nodes: [JournalCategory] = []
        var visited: Set<UUID> = []
        var next = id
        while let current = next, visited.insert(current).inserted,
              let match = first(where: { $0.id == current }) {
            nodes.append(match)
            next = match.parentID
        }
        return nodes.reversed()
    }

    func path(of id: UUID?) -> String {
        let names = ancestry(of: id).map(\.name)
        return names.isEmpty ? "Без категории" : names.joined(separator: " / ")
    }

    func branches(parentID: UUID? = nil) -> [CategoryBranch] {
        filter { $0.parentID == parentID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { category in
                let children = branches(parentID: category.id)
                return CategoryBranch(category: category, children: children.isEmpty ? nil : children)
            }
    }

    mutating func update(id: UUID, name: String, parentID: UUID?) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw JournalMetadata.Failure.emptyName }
        if let parentID {
            let parents = ancestry(of: parentID)
            guard !parents.isEmpty, !parents.contains(where: { $0.id == id }) else {
                throw JournalMetadata.Failure.invalidParent
            }
        }
        guard !contains(where: {
            $0.id != id && $0.parentID == parentID && $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame
        }) else { throw JournalMetadata.Failure.duplicateCategory }
        let value = JournalCategory(id: id, name: cleaned, parentID: parentID)
        if let index = firstIndex(where: { $0.id == id }) { self[index] = value }
        else { append(value) }
    }

    mutating func removeCategory(id: UUID) throws {
        guard !contains(where: { $0.parentID == id }) else { throw JournalMetadata.Failure.categoryHasChildren }
        removeAll { $0.id == id }
    }
}
