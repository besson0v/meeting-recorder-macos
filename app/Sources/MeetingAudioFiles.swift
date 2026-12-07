import Foundation

enum MeetingAudioFiles {
    static let importedFilename = "imported-audio.caf"

    static func imported(in directory: URL) -> URL {
        directory.appendingPathComponent(importedFilename)
    }

    static func rawTracks(in directory: URL) -> [URL] {
        let single = imported(in: directory)
        if FileManager.default.fileExists(atPath: single.path) { return [single] }
        return [microphone(in: directory), system(in: directory)]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func playbackTracks(in directory: URL) -> [URL] {
        let raw = rawTracks(in: directory)
        let cleaned = directory.appendingPathComponent("microphone-clean.caf")
        if FileManager.default.fileExists(atPath: cleaned.path) {
            return raw.map { $0 == microphone(in: directory) ? cleaned : $0 }
        }
        return raw
    }

    static func microphone(in directory: URL) -> URL {
        firstExisting(in: directory, preferred: "microphone.caf", legacy: "microphone.m4a")
    }

    static func system(in directory: URL) -> URL {
        firstExisting(in: directory, preferred: "system-audio.caf", legacy: "system-audio.m4a")
    }

    private static func firstExisting(in directory: URL, preferred: String, legacy: String) -> URL {
        let file = directory.appendingPathComponent(preferred)
        return FileManager.default.fileExists(atPath: file.path) ? file : directory.appendingPathComponent(legacy)
    }
}


enum MeetingMix {
    static let defaultSystemLevel: Float = 0.125

    static func gains(trackCount: Int, systemLevel: Float) -> [Float] {
        guard trackCount == 2 else { return Array(repeating: 1, count: trackCount) }
        let level = min(max(systemLevel, 0), 1)
        let microphone = 1 / (1 + level)
        return [microphone, microphone * level]
    }
}
