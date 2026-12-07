import CryptoKit
import Foundation

enum WhisperModelStore {
    static let filename = "ggml-large-v3.bin"
    static let byteCount = 3_095_033_483
    private static let expectedDigest = "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"
    private static let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin")!

    static var modelsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Recorder Models", isDirectory: true)
    }

    enum Failure: LocalizedError {
        case missing, server, checksum

        var errorDescription: String? {
            switch self {
            case .missing: "Подробная модель ещё не установлена. Откройте «Настройки → Расшифровка» и нажмите «Скачать Large v3»."
            case .server: "Сервер не вернул файл модели. Попробуйте ещё раз."
            case .checksum: "Размер или контрольная сумма модели не совпали. Скачанный файл не установлен."
            }
        }
    }

    static func detailedModel(in runtime: URL, cache: URL = modelsDirectory) -> URL? {
        [runtime, cache].map { $0.appendingPathComponent(filename) }.first {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]))
                .map { $0.isRegularFile == true && $0.fileSize == byteCount } == true
        }
    }

    static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let staged = directory.appendingPathComponent(filename)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let receiver = ModelDownload(destination: staged, report: progress, continuation: continuation)
            let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
            session.downloadTask(with: source).resume()
        }
        try Task.checkCancellation()
        try installDownloadedFile(staged, into: modelsDirectory)
    }

    static func installDownloadedFile(_ file: URL, into cache: URL) throws {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == byteCount else { throw Failure.checksum }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expectedDigest else { throw Failure.checksum }
        let manager = FileManager.default
        try manager.createDirectory(at: cache, withIntermediateDirectories: true)
        let staged = cache.appendingPathComponent(".model-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staged) }
        try manager.moveItem(at: file, to: staged)
        let installed = cache.appendingPathComponent(filename)
        guard rename(staged.path, installed.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

private final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let report: @Sendable (Double) -> Void
    private let continuation: CheckedContinuation<Void, Error>
    // URLSession calls these methods on its serial delegate queue.
    private var staged: Result<Void, Error>?
    private var lastPercent = 0

    init(destination: URL, report: @escaping @Sendable (Double) -> Void, continuation: CheckedContinuation<Void, Error>) {
        self.destination = destination
        self.report = report
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let percent = Int(min(Double(totalBytesWritten) / Double(WhisperModelStore.byteCount), 1) * 100)
        guard percent > lastPercent else { return }
        lastPercent = percent
        report(Double(percent) / 100)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        staged = Result {
            guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else {
                throw WhisperModelStore.Failure.server
            }
            try FileManager.default.moveItem(at: location, to: destination)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(with: staged ?? .failure(WhisperModelStore.Failure.server))
        }
    }
}
