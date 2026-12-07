import Foundation

enum TranscriptionLanguage: String, CaseIterable, Identifiable, Sendable, Codable {
    case russian = "ru", english = "en", german = "de", spanish = "es", french = "fr", automatic = "auto"

    static let preferenceKey = "transcriptionLanguage"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .russian: "Русский"
        case .english: "Английский"
        case .german: "Немецкий"
        case .spanish: "Испанский"
        case .french: "Французский"
        case .automatic: "Автоопределение"
        }
    }
}

enum TranscriptionMode: String, Sendable, CaseIterable, Identifiable {
    case fast
    case detailed

    var id: Self { self }
    var label: String { self == .fast ? "Быстрая" : "Подробная" }

    var modelName: String {
        switch self {
        case .fast: "ggml-large-v3-turbo-q5_0.bin"
        case .detailed: "ggml-large-v3.bin"
        }
    }

    var fileSuffix: String { self == .fast ? "" : "-detailed" }

    func transcriptURL(in directory: URL) -> URL {
        directory.appendingPathComponent("transcript\(fileSuffix).md")
    }
}

enum TranscriptionError: LocalizedError {
    case runtimeMissing
    case conversionFailed(String)
    case recognitionFailed(String)
    case resultMissing

    var errorDescription: String? {
        switch self {
        case .runtimeMissing:
            "Локальная модель расшифровки не найдена в приложении."
        case .conversionFailed(let detail):
            detail.isEmpty ? "Не удалось подготовить аудио." : "Не удалось подготовить аудио. Подробности сохранены в журнале встречи."
        case .recognitionFailed:
            "Локальная расшифровка завершилась с ошибкой. Подробности сохранены в журнале встречи."
        case .resultMissing:
            "Модель завершила работу, но не создала расшифровку."
        }
    }
}

struct TranscriptSegment: Sendable {
    let startMilliseconds: Int
    let endMilliseconds: Int
    let speaker: String
    let text: String
}

final class TranscriptionService: @unchecked Sendable {
    private let fileManager = FileManager.default

    func transcribe(directory: URL, mode: TranscriptionMode = .fast, language: TranscriptionLanguage = .russian, resources: URL? = Bundle.main.resourceURL, persistResult: Bool = true, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard let resources else { throw TranscriptionError.runtimeMissing }
        let runtime = resources.appendingPathComponent("Whisper", isDirectory: true)
        let executable = runtime.appendingPathComponent("whisper-cli")
        guard fileManager.isExecutableFile(atPath: executable.path) else { throw TranscriptionError.runtimeMissing }
        let model: URL
        if mode == .detailed {
            guard let detailed = WhisperModelStore.detailedModel(in: runtime) else { throw WhisperModelStore.Failure.missing }
            model = detailed
        } else {
            model = runtime.appendingPathComponent(mode.modelName)
            guard fileManager.fileExists(atPath: model.path) else { throw TranscriptionError.runtimeMissing }
        }

        try Task.checkCancellation()
        let scratch = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: scratch) }
        progress(0.03)
        let rawMicrophone = MeetingAudioFiles.microphone(in: directory)
        let system = MeetingAudioFiles.system(in: directory)
        let imported = MeetingAudioFiles.imported(in: directory)
        let hasMic = fileManager.fileExists(atPath: rawMicrophone.path)
        let hasSystem = fileManager.fileExists(atPath: system.path)
        let single = fileManager.fileExists(atPath: imported.path)
        var microphoneSegments: [TranscriptSegment] = []
        var systemSegments: [TranscriptSegment] = []

        if hasMic || single {
            let microphoneSource = await Task.detached(priority: .utility) {
                if single { return imported }
                let cleaned = directory.appendingPathComponent("microphone-clean.caf")
                if mode == .detailed, FileManager.default.fileExists(atPath: cleaned.path) { return cleaned }
                return hasSystem && system.pathExtension == "caf"
                    ? (try? OfflineEchoCancellation.prepare(in: directory, resources: resources)) ?? rawMicrophone
                    : rawMicrophone
            }.value
            microphoneSegments = try await recognize(
                source: microphoneSource,
                outputPrefix: scratch.appendingPathComponent("microphone-transcript\(mode.fileSuffix)"),
                speaker: single ? "Запись" : "Я",
                executable: executable,
                model: model, language: language
            )
        }
        progress(0.46)
        if hasSystem, !single {
            systemSegments = try await recognize(
                source: system,
                outputPrefix: scratch.appendingPathComponent("system-transcript\(mode.fileSuffix)"),
                speaker: "Собеседники",
                executable: executable,
                model: model, language: language
            )
        }

        progress(0.92)

        // Keep both independently recognized source tracks intact. Acoustic echo
        // may appear in the microphone transcript, but no transcript-based deletion
        // is allowed to remove unique local speech. The common clock is the capture
        // timeline; segments are only interleaved by their source timestamps.
        let merged = (microphoneSegments + systemSegments).sorted {
            if $0.startMilliseconds == $1.startMilliseconds { return $0.endMilliseconds < $1.endMilliseconds }
            return $0.startMilliseconds < $1.startMilliseconds
        }
        guard !merged.isEmpty else { throw TranscriptionError.resultMissing }

        let body = merged.map { segment in
            "[\(Self.timestamp(segment.startMilliseconds))] \(segment.speaker): \(segment.text)"
        }.joined(separator: "\n\n")
        try Task.checkCancellation()
        if persistResult { try body.write(to: mode.transcriptURL(in: directory), atomically: true, encoding: .utf8) }
        progress(1)
        return body
    }

    private func recognize(source: URL, outputPrefix: URL, speaker: String, executable: URL, model: URL, language: TranscriptionLanguage) async throws -> [TranscriptSegment] {
        try Task.checkCancellation()
        let wave = outputPrefix.appendingPathExtension("wav")
        try? fileManager.removeItem(at: wave)
        defer { try? fileManager.removeItem(at: wave) }
        do {
            try await Task.detached(priority: .utility) { try MonoAudio.writeWhisperWave(source, to: wave) }.value
        } catch {
            let detail = error.localizedDescription
            try? detail.write(to: outputPrefix.appendingPathExtension("conversion-error.log"), atomically: true, encoding: .utf8)
            throw TranscriptionError.conversionFailed(detail)
        }

        if let turns = try? await recognizeTurns(in: wave, speaker: speaker, executable: executable, model: model, language: language),
           !turns.isEmpty {
            let entries: [[String: Any]] = turns.map {
                ["offsets": ["from": $0.startMilliseconds, "to": $0.endMilliseconds], "text": $0.text]
            }
            let json = try JSONSerialization.data(withJSONObject: ["transcription": entries], options: [.prettyPrinted])
            try json.write(to: outputPrefix.appendingPathExtension("json"), options: .atomic)
            return turns
        }

        let recognition = try await runWhisper(executable.path, [
            "-m", model.path,
            "-f", wave.path,
            "-l", language.rawValue,
            "-oj",
            "-of", outputPrefix.path,
            "-t", "6"
        ])
        guard recognition.status == 0 else {
            try? recognition.error.write(to: outputPrefix.appendingPathExtension("whisper-error.log"), atomically: true, encoding: .utf8)
            throw TranscriptionError.recognitionFailed(recognition.error.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let json = outputPrefix.appendingPathExtension("json")
        guard let data = try? Data(contentsOf: json) else { throw TranscriptionError.resultMissing }
        return try parse(data: data, speaker: speaker)
    }

    private func recognizeTurns(in wave: URL, speaker: String, executable: URL, model: URL, language: TranscriptionLanguage) async throws -> [TranscriptSegment] {
        let runtime = executable.deletingLastPathComponent()
        let detector = runtime.appendingPathComponent("whisper-vad-speech-segments")
        let weights = runtime.appendingPathComponent("ggml-silero-v6.2.0.bin")
        guard fileManager.isExecutableFile(atPath: detector.path), fileManager.fileExists(atPath: weights.path) else {
            return []
        }
        let scratch = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: scratch) }
        let duration = try MonoAudio.durationMilliseconds(wave)
        let primary = try await detectSpeech(in: wave, detector: detector, weights: weights)
        let ranges = try await recoverSpeech(in: wave, primary: primary, duration: duration,
                                             detector: detector, weights: weights, scratch: scratch)
        guard !ranges.isEmpty else { return [] }

        var translated: [TranscriptSegment] = []
        // Reuse a loaded model across batches instead of launching it for each utterance.
        for batchStart in stride(from: 0, to: ranges.count, by: 32) {
            let batch = Array(ranges[batchStart..<min(batchStart + 32, ranges.count)])
            let names = batch.indices.map { scratch.appendingPathComponent("turn-\(batchStart + $0)") }
            try await Task.detached(priority: .utility) {
                for (bounds, name) in zip(batch, names) {
                    try MonoAudio.writeClip(wave, range: bounds, to: name.appendingPathExtension("wav"))
                }
            }.value
            var arguments = ["-m", model.path, "-l", language.rawValue, "-oj", "-nt", "-t", "6"]
            for name in names { arguments += ["-f", name.appendingPathExtension("wav").path, "-of", name.path] }
            let recognized = try await runWhisper(executable.path, arguments)
            guard recognized.status == 0 else { throw TranscriptionError.recognitionFailed(recognized.error) }
            for (bounds, name) in zip(batch, names) {
                let json = try Data(contentsOf: name.appendingPathExtension("json"))
                let text = try parse(data: json, speaker: speaker).map(\.text).joined(separator: " ")
                if !text.isEmpty {
                    translated.append(TranscriptSegment(
                        startMilliseconds: bounds.lowerBound, endMilliseconds: bounds.upperBound, speaker: speaker, text: text
                    ))
                }
                try? fileManager.removeItem(at: name.appendingPathExtension("wav"))
            }
        }
        return translated
    }

    private func detectSpeech(in wave: URL, detector: URL, weights: URL) async throws -> [Range<Int>] {
        let result = try await run(detector.path, ["-f", wave.path, "-vm", weights.path, "-vsd", "650", "-vp", "120", "-vmsd", "25", "-np"])
        guard result.status == 0 else { throw TranscriptionError.recognitionFailed(result.error) }
        let pattern = #/Speech segment [0-9]+: start = ([0-9]+(?:\.[0-9]+)?), end = ([0-9]+(?:\.[0-9]+)?)/#
        return result.output.matches(of: pattern).compactMap { match in
            guard let centiseconds = Double(match.1), let endCentiseconds = Double(match.2) else { return nil }
            let start = Int((centiseconds * 10).rounded())
            let end = Int((endCentiseconds * 10).rounded())
            return end > start ? start..<end : nil
        }
    }

    private func recoverSpeech(in wave: URL, primary: [Range<Int>], duration: Int,
                               detector: URL, weights: URL, scratch: URL) async throws -> [Range<Int>] {
        // Silero carries context across a file. Reset it in long gaps where it
        // may have missed a quiet speaker after loud audio or silence.
        var gaps: [Range<Int>] = []
        var cursor = 0
        for turn in primary {
            if turn.lowerBound - cursor >= 3500 {
                gaps.append(cursor..<turn.lowerBound)
            }
            cursor = max(cursor, turn.upperBound)
        }
        if duration - cursor >= 3500 { gaps.append(cursor..<duration) }

        var recovered: [Range<Int>] = []
        let clip = scratch.appendingPathComponent("gap.wav")
        for gap in gaps {
            var fragments: [Range<Int>] = []
            var start = gap.lowerBound
            while start < gap.upperBound {
                let end = min(gap.upperBound, start + 8000)
                try MonoAudio.writeClip(wave, range: start..<end, to: clip)
                let turns = try await detectSpeech(in: clip, detector: detector, weights: weights)
                for turn in turns {
                    let lower = start + turn.lowerBound
                    let upper = min(start + turn.upperBound, end)
                    if upper > lower { fragments.append(lower..<upper) }
                }
                if end == gap.upperBound { break }
                start += 6000
            }
            for fragment in fragments.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = recovered.last, fragment.lowerBound <= last.upperBound {
                    recovered[recovered.count - 1] = last.lowerBound..<max(last.upperBound, fragment.upperBound)
                } else {
                    recovered.append(fragment)
                }
            }
        }
        return (primary + recovered).sorted { $0.lowerBound < $1.lowerBound }
    }

    private func parse(data: Data, speaker: String) throws -> [TranscriptSegment] {
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = root["transcription"] as? [[String: Any]]
        else { throw TranscriptionError.resultMissing }

        return items.compactMap { item in
            guard let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let offsets = item["offsets"] as? [String: Any]
            let start = offsets?["from"] as? Int ?? 0
            let end = offsets?["to"] as? Int ?? start
            return TranscriptSegment(startMilliseconds: start, endMilliseconds: end, speaker: speaker, text: text)
        }
    }

    private func runWhisper(_ executable: String, _ arguments: [String]) async throws -> (status: Int32, output: String, error: String) {
        let result = try await run(executable, arguments)
        if result.status != 0 {
            return try await run(executable, arguments + ["-ng"])
        }
        return result
    }

    private func run(_ executable: String, _ arguments: [String]) async throws -> (status: Int32, output: String, error: String) {
        try Task.checkCancellation()
        let handle = WhisperProcess()
        return try await withTaskCancellationHandler {
            let result = try await Task.detached(priority: .utility) {
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: directory) }
            let output = directory.appendingPathComponent("stdout")
            let errors = directory.appendingPathComponent("stderr")
            try Data().write(to: output)
            try Data().write(to: errors)
            let stdout = try FileHandle(forWritingTo: output)
            let stderr = try FileHandle(forWritingTo: errors)
            defer { try? stdout.close(); try? stderr.close() }
            let process = Process()
            let executableURL = URL(fileURLWithPath: executable)
            process.executableURL = executableURL
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["DYLD_LIBRARY_PATH"] = executableURL.deletingLastPathComponent().path
            process.environment = environment
            process.standardOutput = stdout
            process.standardError = stderr
            try handle.start(process)
            process.waitUntilExit()
            return (process.terminationStatus,
                    try String(contentsOf: output, encoding: .utf8),
                    try String(contentsOf: errors, encoding: .utf8))
            }.value
            try Task.checkCancellation()
            return result
        } onCancel: { handle.cancel() }
    }

    private static func timestamp(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

}

private final class WhisperProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    func start(_ process: Process) throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
            self.process = process
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }
}
