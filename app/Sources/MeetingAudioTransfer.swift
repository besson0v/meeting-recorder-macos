@preconcurrency import AVFoundation
import Foundation

enum MeetingAudioTransfer {
    enum Failure: LocalizedError {
        case invalidAudio, invalidArchive, exportFailed, archiveTooLarge

        var errorDescription: String? {
            switch self {
            case .invalidAudio: "Не удалось открыть аудио. Попробуйте WAV, M4A, MP3, AIFF или CAF."
            case .invalidArchive: "Это не поддерживаемый архив дорожек Meeting Recorder, либо он повреждён."
            case .exportFailed: "Не удалось сохранить аудиофайл."
            case .archiveTooLarge: "Архив дорожек превышает допустимый размер."
            }
        }
    }

    struct ImportResult: Sendable {
        let directory: URL
        let metadata: MeetingMetadata
        let duration: TimeInterval
    }

    private struct Manifest: Codable {
        let format: String
        let title: String
        let date: Date
        let tracks: [String]
    }

    private static let manifestName = "meeting-audio.json"
    private static let permittedTracks = Set([
        "microphone.caf", "microphone.m4a", "system-audio.caf", "system-audio.m4a", MeetingAudioFiles.importedFilename
    ])
    private static let maxArchiveBytes: Int64 = 24 * 1024 * 1024 * 1024

    static func duration(in directory: URL) -> TimeInterval? {
        MeetingAudioFiles.rawTracks(in: directory)
            .compactMap { try? validDuration($0) }
            .max()
    }

    static func importAudio(from source: URL, into root: URL, id: UUID) throws -> ImportResult {
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".import-\(id.uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let metadata: MeetingMetadata
        if source.pathExtension.caseInsensitiveCompare("zip") == .orderedSame {
            metadata = try extractArchive(source, to: staging)
        } else {
            let input: AVAudioFile
            do { input = try AVAudioFile(forReading: source) }
            catch { throw Failure.invalidAudio }
            _ = try validDuration(source)
            let output = try AVAudioFile(forWriting: MeetingAudioFiles.imported(in: staging),
                                         settings: input.processingFormat.settings,
                                         commonFormat: input.processingFormat.commonFormat,
                                         interleaved: input.processingFormat.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384) else {
                throw Failure.invalidAudio
            }
            while input.framePosition < input.length {
                let remaining = AVAudioFrameCount(min(Int64(buffer.frameCapacity), input.length - input.framePosition))
                try input.read(into: buffer, frameCount: remaining)
                guard buffer.frameLength > 0 else { throw Failure.invalidAudio }
                try output.write(from: buffer)
            }
            metadata = MeetingMetadata(title: source.deletingPathExtension().lastPathComponent, date: .now)
        }
        guard let duration = duration(in: staging) else { throw Failure.invalidAudio }
        try metadata.save(in: staging)
        try files.moveItem(at: staging, to: directory)
        return ImportResult(directory: directory, metadata: metadata, duration: duration)
    }

    static func exportArchive(from directory: URL, to destination: URL, title: String, date: Date) throws {
        let tracks = MeetingAudioFiles.rawTracks(in: directory)
        guard !tracks.isEmpty else { throw Failure.invalidAudio }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let manifest = scratch.appendingPathComponent(manifestName)
        try JournalMetadata.write(Manifest(format: "MeetingRecorderAudio/1", title: title, date: date,
                                           tracks: tracks.map(\.lastPathComponent)), to: manifest)
        try publish(to: destination, extension: "zip") { temp in
            try run("/usr/bin/zip", ["-q", "-0", "-j", temp.path, manifest.path] + tracks.map(\.path))
        }
    }

    static func exportWAV(from directory: URL, to destination: URL,
                          systemLevel: Float = MeetingMix.defaultSystemLevel) throws {
        let sources = MeetingAudioFiles.playbackTracks(in: directory)
        guard !sources.isEmpty else { throw Failure.invalidAudio }
        let audio = try sources.map { try AVAudioFile(forReading: $0) }
        let engine = AVAudioEngine()
        let rate = 48_000.0
        guard let renderFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            throw Failure.exportFailed
        }
        let gains = MeetingMix.gains(trackCount: audio.count, systemLevel: systemLevel)
        let nodes = zip(audio, gains).map { file, gain in
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: file.processingFormat)
            player.volume = gain
            player.scheduleFile(file, at: nil)
            return player
        }
        try engine.enableManualRenderingMode(.offline, format: renderFormat, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        nodes.forEach { $0.play() }
        let frameCount = audio.map {
            AVAudioFramePosition(ceil(Double($0.length) * rate / $0.processingFormat.sampleRate))
        }.max() ?? 0
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw Failure.exportFailed
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        try publish(to: destination, extension: "wav") { temp in
            let output = try AVAudioFile(forWriting: temp, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            var retries = 0
            while engine.manualRenderingSampleTime < frameCount {
                let count = AVAudioFrameCount(min(frameCount - engine.manualRenderingSampleTime, Int64(buffer.frameCapacity)))
                let status = try engine.renderOffline(count, to: buffer)
                if status == .success || status == .insufficientDataFromInputNode, buffer.frameLength > 0 {
                    try output.write(from: buffer)
                    retries = 0
                } else {
                    retries += 1
                    if status == .error || retries > 16 { throw Failure.exportFailed }
                }
            }
        }
    }

    private static func validDuration(_ url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        guard seconds.isFinite, seconds > 0 else { throw Failure.invalidAudio }
        return seconds
    }

    private static func extractArchive(_ source: URL, to directory: URL) throws -> MeetingMetadata {
        let scratch = directory.appendingPathComponent("archive-list.txt")
        defer { try? FileManager.default.removeItem(at: scratch) }
        do {
            try run("/usr/bin/unzip", ["-Z1", source.path], to: scratch, maxBytes: 16_384)
            let entries = try String(contentsOf: scratch, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
            guard Set(entries).count == entries.count, entries.contains(manifestName),
                  Set(entries).subtracting([manifestName]).isSubset(of: permittedTracks) else { throw Failure.invalidArchive }
            let manifestURL = directory.appendingPathComponent(manifestName)
            defer { try? FileManager.default.removeItem(at: manifestURL) }
            try run("/usr/bin/unzip", ["-p", source.path, manifestName], to: manifestURL, maxBytes: 16_384)
            guard let manifest = JournalMetadata.read(Manifest.self, from: manifestURL),
                  manifest.format == "MeetingRecorderAudio/1",
                  Set(manifest.tracks) == Set(entries).subtracting([manifestName]),
                  manifest.tracks.count == entries.count - 1,
                  !manifest.tracks.isEmpty, manifest.tracks.count <= 2 else { throw Failure.invalidArchive }
            let micCount = manifest.tracks.filter { $0.hasPrefix("microphone.") }.count
            let systemCount = manifest.tracks.filter { $0.hasPrefix("system-audio.") }.count
            let single = manifest.tracks == [MeetingAudioFiles.importedFilename]
            guard single || (micCount <= 1 && systemCount <= 1 && micCount + systemCount == manifest.tracks.count) else {
                throw Failure.invalidArchive
            }
            var remaining = maxArchiveBytes
            for name in manifest.tracks {
                let file = directory.appendingPathComponent(name)
                remaining -= try run("/usr/bin/unzip", ["-p", source.path, name], to: file, maxBytes: remaining)
                _ = try validDuration(file)
            }
            return MeetingMetadata(title: manifest.title, date: manifest.date)
        } catch Failure.archiveTooLarge {
            throw Failure.archiveTooLarge
        } catch {
            throw Failure.invalidArchive
        }
    }

    private static func publish(to destination: URL, extension fileExtension: String, write: (URL) throws -> Void) throws {
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(fileExtension)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try write(temp)
        if rename(temp.path, destination.path) != 0 { throw Failure.exportFailed }
    }

    @discardableResult
    private static func run(_ executable: String, _ arguments: [String], to output: URL? = nil,
                            maxBytes: Int64 = 0) throws -> Int64 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = output == nil ? FileHandle.nullDevice : pipe
        try process.run()
        var count: Int64 = 0
        if let output {
            do {
                try Data().write(to: output)
                let target = try FileHandle(forWritingTo: output)
                defer { try? target.close() }
                while let chunk = try pipe.fileHandleForReading.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    count += Int64(chunk.count)
                    guard count <= maxBytes else { throw Failure.archiveTooLarge }
                    try target.write(contentsOf: chunk)
                }
            } catch {
                if process.isRunning { process.terminate() }
                try? pipe.fileHandleForReading.close()
                process.waitUntilExit()
                throw error
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.exportFailed }
        return count
    }
}
