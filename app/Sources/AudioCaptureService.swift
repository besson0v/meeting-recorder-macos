@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
@preconcurrency import ScreenCaptureKit
import Foundation

enum CaptureError: LocalizedError {
    case microphoneDenied, screenCaptureDenied, noDisplay, couldNotStartMicrophone
    case invalidAudio

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Разрешите Meeting Recorder доступ к микрофону."
        case .screenCaptureDenied: "Разрешите Meeting Recorder запись системного звука."
        case .noDisplay: "Не удалось найти экран для захвата системного звука."
        case .couldNotStartMicrophone: "Не удалось запустить запись микрофона."
        case .invalidAudio: "Запись аудио прервалась. Сохранённые дорожки доступны в папке встречи."
        }
    }
}

final class AudioCaptureService: NSObject, @unchecked Sendable {
    var onLevels: (@Sendable (Float, Float) -> Void)?

    private enum Source: String, CaseIterable {
        case microphone = "microphone"
        case system = "system-audio"
    }

    private let queue = DispatchQueue(label: "com.mbessonov.meetingrecorder.capture")
    private var engine: AVAudioEngine?
    private var stream: SCStream?
    // Written and read only on queue, including disk writes.
    private var directory: URL?
    private var started: CMTime?
    private var ended: CMTime?
    private var pauseEvents: [(Bool, CMTime)] = []
    private var tracks: [Source: Track] = [:]
    private var levels: [Source: Float] = [:]
    private var failure: (any Error)?

    func start(in directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CaptureError.microphoneDenied }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw CaptureError.noDisplay }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.width = 2
            configuration.height = 2
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            self.stream = stream
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            try await stream.startCapture()
            try startMicrophone()
            queue.sync {
                self.directory = directory
                started = Self.now
            }
        } catch {
            _ = await stop()
            throw error
        }
    }

    func setPaused(_ paused: Bool) {
        let time = Self.now
        queue.sync {
            guard started != nil, ended == nil else { return }
            pauseEvents.append((paused, time))
            if paused {
                levels.removeAll()
                onLevels?(0, 0)
            }
        }
    }

    @discardableResult
    func stop() async -> (any Error)? {
        let end = Self.now
        queue.sync { ended = end }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        try? await stream?.stopCapture()
        stream = nil
        return queue.sync {
            defer {
                directory = nil
                started = nil
                ended = nil
                pauseEvents.removeAll()
                tracks.removeAll()
                levels.removeAll()
                failure = nil
            }
            for track in tracks.values {
                do {
                    let timeline = makeTimeline(scale: track.scale)
                    if let count = timeline?.finalFrameCount { try track.pad(to: count) }
                } catch { failure = failure ?? error }
            }
            if started != nil, tracks.count != Source.allCases.count { failure = failure ?? CaptureError.invalidAudio }
            return failure
        }
    }

    private static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    private func startMicrophone() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw CaptureError.couldNotStartMicrophone
        }
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, timestamp in
            guard let self, timestamp.isHostTimeValid else { return }
            let pts = CMClockMakeHostTimeFromSystemUnits(timestamp.hostTime)
            guard let snapshot = try? Track.copy(buffer, offset: 0, count: Int(buffer.frameLength)) else { return }
            let captured = CapturedBuffer(buffer: snapshot)
            self.queue.async { self.write(captured.buffer, at: pts, source: .microphone) }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
    }

    private func makeTimeline(scale: Int32) -> CaptureTimeline? {
        guard let started else { return nil }
        func frames(_ time: CMTime) -> Int64 {
            CMTimeConvertScale(time - started, timescale: scale, method: .roundHalfAwayFromZero).value
        }
        var timeline = CaptureTimeline(start: 0)
        for (paused, time) in pauseEvents { timeline.setPaused(paused, at: frames(time)) }
        if let ended { timeline.stop(at: frames(ended)) }
        return timeline
    }

    private func write(_ buffer: AVAudioPCMBuffer, at pts: CMTime, source: Source) {
        guard let started, let directory, pts.isNumeric, buffer.frameLength > 0 else { return }
        let scale = Int32(buffer.format.sampleRate.rounded())
        guard scale > 0, let timeline = makeTimeline(scale: scale) else { return }
        let start = CMTimeConvertScale(pts - started, timescale: scale, method: .roundHalfAwayFromZero).value
        // A mismatched clock must not create arbitrarily large silent files.
        let watermark = CMTimeConvertScale(Self.now - started, timescale: scale, method: .roundHalfAwayFromZero).value
        guard start >= -Int64(scale)*5, start <= watermark + Int64(scale) else {
            failure = failure ?? CaptureError.invalidAudio
            return
        }
        let slices = timeline.slices(for: start..<(start + Int64(buffer.frameLength)),
                                     committingThrough: watermark)
        do {
            let track: Track
            if let existing = tracks[source] {
                guard existing.format == buffer.format else { throw CaptureError.invalidAudio }
                track = existing
            } else {
                track = try Track(format: buffer.format, url: directory.appendingPathComponent(source.rawValue + ".caf"))
                tracks[source] = track
            }
            for slice in slices { try track.write(buffer, slice: slice) }
            if !slices.isEmpty {
                levels[source] = Track.level(buffer)
                onLevels?(levels[.microphone] ?? 0, levels[.system] ?? 0)
            }
        } catch {
            failure = failure ?? error
        }
    }

    private struct CapturedBuffer: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
    }

    private final class Track {
        let format: AVAudioFormat
        let scale: Int32
        let file: AVAudioFile

        init(format: AVAudioFormat, url: URL) throws {
            self.format = format
            self.scale = Int32(format.sampleRate.rounded())
            file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        }

        func pad(to frame: Int64) throws {
            guard frame > file.framePosition else { return }
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
                throw CaptureError.invalidAudio
            }
            while frame > file.framePosition {
                silence.frameLength = AVAudioFrameCount(min(4096, frame - file.framePosition))
                for channel in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                    if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
                }
                try file.write(from: silence)
            }
        }

        func write(_ input: AVAudioPCMBuffer, slice: CaptureTimeline.Slice) throws {
            let position = max(file.framePosition, slice.destination.lowerBound)
            let count = slice.destination.upperBound - position
            guard count > 0 else { return }
            try pad(to: position)
            let offset = slice.source.lowerBound + position - slice.destination.lowerBound
            try file.write(from: Self.copy(input, offset: Int(offset), count: Int(count)))
        }

        static func copy(_ input: AVAudioPCMBuffer, offset: Int, count: Int) throws -> AVAudioPCMBuffer {
            let format = input.format
            guard count > 0, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                throw CaptureError.invalidAudio
            }
            output.frameLength = AVAudioFrameCount(count)
            let stride = Int(format.streamDescription.pointee.mBytesPerFrame)
            guard stride > 0 else { throw CaptureError.invalidAudio }
            let from = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
            let to = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
            guard from.count == to.count else { throw CaptureError.invalidAudio }
            for (a, b) in zip(from, to) {
                let length = count * stride
                let skip = offset * stride
                guard let inputData = a.mData, let outputData = b.mData,
                      Int(a.mDataByteSize) >= skip + length, Int(b.mDataByteSize) >= length else {
                    throw CaptureError.invalidAudio
                }
                memcpy(outputData, inputData.advanced(by: skip), length)
            }
            return output
        }

        static func level(_ buffer: AVAudioPCMBuffer) -> Float {
            guard buffer.format.commonFormat == .pcmFormatFloat32 else { return 0 }
            var peak: Float = 0
            for channel in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                guard let data = channel.mData else { continue }
                let values = data.assumingMemoryBound(to: Float.self)
                for index in 0..<(Int(channel.mDataByteSize) / MemoryLayout<Float>.stride) {
                    peak = max(peak, abs(values[index]))
                }
            }
            return max(0, min(1, (20 * log10(max(peak, 0.00001)) + 55) / 55))
        }
    }
}

extension AudioCaptureService: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let description = sampleBuffer.formatDescription,
              sampleBuffer.numSamples > 0 else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = AVAudioFrameCount(sampleBuffer.numSamples)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else {
            failure = failure ?? CaptureError.invalidAudio
            return
        }
        buffer.frameLength = count
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList
        ) == noErr else {
            failure = failure ?? CaptureError.invalidAudio
            return
        }
        write(buffer, at: sampleBuffer.presentationTimeStamp, source: .system)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { self.failure = self.failure ?? error }
    }
}
