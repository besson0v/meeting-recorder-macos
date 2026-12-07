@preconcurrency import AVFoundation
import Foundation

enum MonoAudio {
    enum Failure: Error { case format, conversion }
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!

    static func convert(_ source: URL, consume: (AVAudioPCMBuffer) throws -> Void) throws {
        let file = try AVAudioFile(forReading: source)
        let inputFormat = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 16_384) else {
            throw Failure.format
        }
        if inputFormat == format {
            while file.framePosition < file.length {
                try file.read(into: input)
                guard input.frameLength > 0 else { break }
                try consume(input)
            }
            return
        }
        guard let monoInput = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1),
              let converter = AVAudioConverter(from: monoInput, to: format),
              let feedBuffer = AVAudioPCMBuffer(pcmFormat: monoInput, frameCapacity: input.frameCapacity),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            throw Failure.format
        }
        let feed = Feed(file: file, buffer: input, mono: feedBuffer)
        while true {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { packetCount, state in
                feed.next(packetCount, state)
            }
            if let failure = feed.error { throw failure }
            if let error { throw error }
            if status == .error { throw Failure.conversion }
            if output.frameLength > 0 { try consume(output) }
            if status == .endOfStream { return }
            if status == .inputRanDry && output.frameLength == 0 { throw Failure.conversion }
        }
    }

    static func writeWhisperWave(_ source: URL, to destination: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let target = try AVAudioFile(forWriting: destination, settings: settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        try convert(source) { try target.write(from: $0) }
    }

    static func durationMilliseconds(_ source: URL) throws -> Int {
        let file = try AVAudioFile(forReading: source)
        return Int(Double(file.length) / file.fileFormat.sampleRate * 1000)
    }

    static func writeClip(_ source: URL, range: Range<Int>, to destination: URL) throws {
        let file = try AVAudioFile(forReading: source)
        let framesPerMillisecond = Int64(file.fileFormat.sampleRate / 1_000)
        let first = min(file.length, Int64(range.lowerBound) * framesPerMillisecond)
        let end = min(file.length, Int64(range.upperBound) * framesPerMillisecond)
        guard first < end, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw Failure.format
        }
        let output = try AVAudioFile(forWriting: destination, settings: file.fileFormat.settings,
                                     commonFormat: file.processingFormat.commonFormat, interleaved: false)
        file.framePosition = first
        while file.framePosition < end {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(end - file.framePosition, 4096)))
            guard buffer.frameLength > 0 else { throw Failure.conversion }
            try output.write(from: buffer)
        }
    }

    private final class Feed: @unchecked Sendable {
        let file: AVAudioFile
        let buffer: AVAudioPCMBuffer
        let mono: AVAudioPCMBuffer
        var error: (any Error)?

        init(file: AVAudioFile, buffer: AVAudioPCMBuffer, mono: AVAudioPCMBuffer) {
            self.file = file
            self.buffer = buffer
            self.mono = mono
        }

        func next(_ packets: AVAudioPacketCount, _ state: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            do {
                let remaining = file.length - file.framePosition
                guard remaining > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                let requested = min(Int64(packets), Int64(buffer.frameCapacity), remaining)
                try file.read(into: buffer, frameCount: AVAudioFrameCount(requested))
                if buffer.frameLength > 0 {
                    guard let channels = buffer.floatChannelData, let output = mono.floatChannelData?[0] else {
                        throw Failure.format
                    }
                    let frames = Int(buffer.frameLength)
                    let count = Int(buffer.format.channelCount)
                    let scale = 1 / Float(count)
                    for frame in 0..<frames {
                        var sum: Float = 0
                        for channel in 0..<count { sum += channels[channel][frame * buffer.stride] }
                        output[frame] = sum * scale
                    }
                    mono.frameLength = buffer.frameLength
                    state.pointee = .haveData
                    return mono
                }
            } catch {
                self.error = error
            }
            state.pointee = .endOfStream
            return nil
        }
    }
}
