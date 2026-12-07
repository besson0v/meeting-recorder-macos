import Foundation
import CryptoKit
import Darwin

enum JournalStorage {
    static let folderKey = "journalFolder"
    static let migratedKey = "journalMigration1"
    static var standard: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Recorder", isDirectory: true)
    }
    static var legacy: [URL] {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ["Meeting Recorder Candidate", "Meeting Recorder"].map {
            base.appendingPathComponent($0).appendingPathComponent("Meetings")
        }
    }

    enum Failure: LocalizedError {
        case conflict(String), copyMismatch, invalidLocation, busy
        var errorDescription: String? {
            switch self {
            case .conflict(let name): "В выбранной папке уже есть отличающаяся запись или категория «\(name)». Выберите другую папку."
            case .copyMismatch: "Копия журнала не прошла проверку."
            case .invalidLocation: "Выберите папку вне текущего журнала и его подпапок."
            case .busy: "Дождитесь завершения записи, импорта или расшифровки."
            }
        }
    }

    static func meetings(in folder: URL) -> URL {
        folder.appendingPathComponent("Meetings", isDirectory: true)
    }

    static func ensure(_ folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: meetings(in: folder), withIntermediateDirectories: true)
        let probe = folder.appendingPathComponent(".write-test-\(UUID())")
        try Data().write(to: probe)
        try fm.removeItem(at: probe)
    }

    static func available(_ folder: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: folder.path)
    }

    static func directories(in root: URL) -> [URL] {
        guard let listing = opendir(root.path) else { return [] }
        defer { closedir(listing) }
        var entries: [URL] = []
        while let record = readdir(listing) {
            let size = Int(record.pointee.d_namlen)
            let name = withUnsafeBytes(of: &record.pointee.d_name) {
                String(decoding: $0.prefix(size), as: UTF8.self)
            }
            guard UUID(uuidString: name) != nil else { continue }
            let url = root.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { entries.append(url) }
        }
        return entries
    }

    static func validateTarget(_ target: URL, sources: [URL]) throws {
        let path = target.resolvingSymlinksInPath().standardizedFileURL.path
        for source in sources {
            let old = source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            if path == old || path.hasPrefix(old + "/") || old.hasPrefix(path + "/") {
                throw Failure.invalidLocation
            }
        }
    }

    static func merge(sources: [URL], into target: URL, only ids: Set<UUID>? = nil) throws {
        try validateTarget(target, sources: sources)
        let fm = FileManager.default
        try ensure(target)
        let root = meetings(in: target)
        let stage = target.appendingPathComponent(".migration-\(UUID())")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let categoriesFile = target.appendingPathComponent("categories.json")
        var categories = try loadCategories(categoriesFile)
        var copies: [(URL, URL)] = []
        var known: [UUID: URL] = [:]
        for destination in directories(in: root) {
            if let id = UUID(uuidString: destination.lastPathComponent) { known[id] = destination }
        }
        for source in sources {
            let sourceEntries = directories(in: source).filter { entry in
                guard let id = UUID(uuidString: entry.lastPathComponent) else { return false }
                return ids?.contains(id) ?? true
            }
            let incoming = try loadCategories(source.deletingLastPathComponent().appendingPathComponent("categories.json"))
            let relevant = ids == nil ? Set(incoming.map(\.id)) :
                Set(sourceEntries.flatMap { entry in incoming.ancestry(of: MeetingMetadata.load(in: entry)?.categoryID).map(\.id) })
            for category in incoming where relevant.contains(category.id) {
                if let old = categories.first(where: { $0.id == category.id }) {
                    guard old == category || ids != nil else { throw Failure.conflict(category.name) }
                } else {
                    categories.append(category)
                }
            }
            for entry in sourceEntries {
                guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
                if let destination = known[id] {
                    guard try inventory(entry) == inventory(destination) else { throw Failure.conflict(entry.lastPathComponent) }
                    continue
                }
                let snapshot = try inventory(entry)
                let temporary = stage.appendingPathComponent(entry.lastPathComponent)
                try fm.copyItem(at: entry, to: temporary)
                for path in try scratchEntries(in: temporary) { try fm.removeItem(at: path) }
                guard try inventory(temporary) == snapshot, try inventory(entry) == snapshot else { throw Failure.copyMismatch }
                let sourceAttributes = try fm.attributesOfItem(atPath: entry.path)
                let dates = sourceAttributes.filter { $0.key == .creationDate || $0.key == .modificationDate }
                try fm.setAttributes(dates, ofItemAtPath: temporary.path)
                let destination = root.appendingPathComponent(entry.lastPathComponent)
                copies.append((temporary, destination))
                known[id] = temporary
            }
        }
        var moved: [URL] = []
        do {
            for (temporary, destination) in copies {
                try fm.moveItem(at: temporary, to: destination)
                moved.append(destination)
            }
            let expected = Set(known.keys)
            var visible: Set<UUID> = []
            for _ in 0..<12 {
                visible = Set(directories(in: root).compactMap { UUID(uuidString: $0.lastPathComponent) })
                if expected.isSubset(of: visible) { break }
                Thread.sleep(forTimeInterval: 0.15)
            }
            guard expected.isSubset(of: visible) else { throw Failure.copyMismatch }
            if !categories.isEmpty { try JournalMetadata.write(categories, to: categoriesFile) }
        } catch {
            for destination in moved { try? fm.removeItem(at: destination) }
            throw error
        }
    }

    private static func loadCategories(_ url: URL) throws -> [JournalCategory] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([JournalCategory].self, from: Data(contentsOf: url))
    }

    private static func transient(_ name: String) -> Bool {
        name == ".transcription-lock" || name.hasPrefix(".processing-") ||
            (name.contains("-transcript") && name.hasSuffix(".wav"))
    }

    private static func scratchEntries(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
            transient($0.lastPathComponent)
        }
    }

    private static func inventory(_ directory: URL) throws -> [String: SHA256Digest] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw Failure.copyMismatch
        }
        var result: [String: SHA256Digest] = [:]
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw Failure.copyMismatch }
            guard values.isRegularFile == true, !transient(file.lastPathComponent) else { continue }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var digest = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { digest.update(data: data) }
            let prefix = directory.standardizedFileURL.path + "/"
            guard file.standardizedFileURL.path.hasPrefix(prefix) else { throw Failure.copyMismatch }
            result[String(file.standardizedFileURL.path.dropFirst(prefix.count))] = digest.finalize()
        }
        return result
    }
}
