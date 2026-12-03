import Foundation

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

    func transcribe(directory: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        guard let resources = Bundle.main.resourceURL else { throw TranscriptionError.runtimeMissing }
        let runtime = resources.appendingPathComponent("Whisper", isDirectory: true)
        let executable = runtime.appendingPathComponent("whisper-cli")
        let model = runtime.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin")
        guard fileManager.isExecutableFile(atPath: executable.path), fileManager.fileExists(atPath: model.path) else {
            throw TranscriptionError.runtimeMissing
        }

        progress(0.03)
        let microphoneSource = fileManager.fileExists(atPath: directory.appendingPathComponent("microphone.caf").path)
            ? directory.appendingPathComponent("microphone.caf")
            : directory.appendingPathComponent("microphone.m4a")
        let microphoneSegments = try await recognize(
            source: microphoneSource,
            outputPrefix: directory.appendingPathComponent("microphone-transcript"),
            speaker: "Я",
            executable: executable,
            model: model
        )
        progress(0.46)
        let systemSegments = try await recognize(
            source: directory.appendingPathComponent("system-audio.m4a"),
            outputPrefix: directory.appendingPathComponent("system-transcript"),
            speaker: "Собеседники",
            executable: executable,
            model: model
        )

        progress(0.92)

        // With laptop speakers, the microphone can also hear the remote side.
        // Remove only strongly matching, time-overlapping echo segments and keep
        // the clean system-audio version. Unique microphone speech stays intact.
        let cleanMicrophone = microphoneSegments.filter { microphoneSegment in
            !systemSegments.contains { systemSegment in
                Self.overlaps(microphoneSegment, systemSegment) &&
                Self.wordSimilarity(microphoneSegment.text, systemSegment.text) >= 0.48
            }
        }
        let merged = (cleanMicrophone + systemSegments).sorted {
            if $0.startMilliseconds == $1.startMilliseconds { return $0.endMilliseconds < $1.endMilliseconds }
            return $0.startMilliseconds < $1.startMilliseconds
        }
        guard !merged.isEmpty else { throw TranscriptionError.resultMissing }

        let body = merged.map { segment in
            "[\(Self.timestamp(segment.startMilliseconds))] \(segment.speaker): \(segment.text)"
        }.joined(separator: "\n\n")
        try body.write(to: directory.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        progress(1)
        return body
    }

    private func recognize(source: URL, outputPrefix: URL, speaker: String, executable: URL, model: URL) async throws -> [TranscriptSegment] {
        let wave = outputPrefix.appendingPathExtension("wav")
        try? fileManager.removeItem(at: wave)
        let conversion = try await run("/usr/bin/afconvert", [
            source.path, wave.path, "-f", "WAVE", "-d", "LEI16@16000", "-c", "1"
        ])
        guard conversion.status == 0 else {
            try? conversion.error.write(to: outputPrefix.appendingPathExtension("conversion-error.log"), atomically: true, encoding: .utf8)
            throw TranscriptionError.conversionFailed(conversion.error.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        defer { try? fileManager.removeItem(at: wave) }
        let recognition = try await run(executable.path, [
            "-m", model.path,
            "-f", wave.path,
            "-l", "auto",
            "-oj",
            "-of", outputPrefix.path,
            "-nt",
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

    private func run(_ executable: String, _ arguments: [String]) async throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        let output = Pipe()
        let error = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let runtime = Bundle.main.resourceURL?.appendingPathComponent("Whisper").path {
            var environment = ProcessInfo.processInfo.environment
            environment["DYLD_LIBRARY_PATH"] = runtime
            process.environment = environment
        }
        process.standardOutput = output
        process.standardError = error
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { process in
                let stdout = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let stderr = String(data: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                continuation.resume(returning: (process.terminationStatus, stdout, stderr))
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    private static func timestamp(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

    private static func overlaps(_ lhs: TranscriptSegment, _ rhs: TranscriptSegment) -> Bool {
        let overlap = min(lhs.endMilliseconds, rhs.endMilliseconds) - max(lhs.startMilliseconds, rhs.startMilliseconds)
        let shortest = max(1, min(lhs.endMilliseconds - lhs.startMilliseconds, rhs.endMilliseconds - rhs.startMilliseconds))
        return overlap > 0 && Double(overlap) / Double(shortest) >= 0.35
    }

    private static func wordSimilarity(_ lhs: String, _ rhs: String) -> Double {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 })
        }
        let left = words(lhs)
        let right = words(rhs)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        return Double(left.intersection(right).count) / Double(min(left.count, right.count))
    }
}
