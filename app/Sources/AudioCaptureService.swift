@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
@preconcurrency import ScreenCaptureKit
import Foundation

enum CaptureError: LocalizedError {
    case microphoneDenied
    case screenCaptureDenied
    case noDisplay
    case couldNotStartMicrophone

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Нет доступа к микрофону. Разрешите его в Системных настройках → Конфиденциальность и безопасность → Микрофон."
        case .screenCaptureDenied: "Нет доступа к системному звуку. Разрешите запись экрана и системного аудио в Системных настройках → Конфиденциальность и безопасность."
        case .noDisplay: "Не удалось найти экран для захвата системного звука."
        case .couldNotStartMicrophone: "Не удалось запустить запись микрофона."
        }
    }
}

final class AudioCaptureService: NSObject, @unchecked Sendable {
    var onLevels: (@Sendable (Float, Float) -> Void)?

    private let systemQueue = DispatchQueue(label: "com.mbessonov.meetingrecorder.system-audio")
    private let microphoneQueue = DispatchQueue(label: "com.mbessonov.meetingrecorder.microphone")
    private var microphoneEngine: AVAudioEngine?
    private var microphoneFile: AVAudioFile?
    private var latestMicrophoneLevel: Float = 0
    private var latestSystemLevel: Float = 0
    private var microphoneGain: Float = 1
    private var stream: SCStream?
    private var systemWriter: AVAssetWriter?
    private var systemInput: AVAssetWriterInput?
    private var systemSessionStarted = false
    private var isPaused = false

    func start(in directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard await requestMicrophonePermission() else { throw CaptureError.microphoneDenied }
        try startMicrophone(at: directory.appendingPathComponent("microphone.caf"))
        do {
            try await startSystemAudio(at: directory.appendingPathComponent("system-audio.m4a"))
        } catch {
            stopMicrophone()
            throw error
        }
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            latestMicrophoneLevel = 0
            latestSystemLevel = 0
            publishLevels()
        }
    }

    func stop() async {
        stopMicrophone()
        try? await stream?.stopCapture()
        stream = nil

        await withCheckedContinuation { continuation in
            systemQueue.async { [weak self] in
                guard let self else { continuation.resume(); return }
                self.systemInput?.markAsFinished()
                if let writer = self.systemWriter, writer.status == .writing {
                    writer.finishWriting { continuation.resume() }
                } else {
                    continuation.resume()
                }
                self.systemWriter = nil
                self.systemInput = nil
                self.systemSessionStarted = false
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func startMicrophone(at url: URL) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode

        // Do not enable AVAudioEngine voice processing here. On the target M1 Pro
        // it exposes a 9-channel processing format, makes the microphone almost
        // inaudible after downmixing and can duck the Mac's speaker output.
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0,
              let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: inputFormat.sampleRate,
                channels: 1,
                interleaved: false
              ) else {
            throw CaptureError.couldNotStartMicrophone
        }
        let converter = AVAudioConverter(from: inputFormat, to: monoFormat)
        guard let converter else { throw CaptureError.couldNotStartMicrophone }
        let file = try AVAudioFile(forWriting: url, settings: monoFormat.settings)
        microphoneFile = file
        microphoneEngine = engine

        input.installTap(onBus: 0, bufferSize: 1_024, format: inputFormat) { [weak self] buffer, _ in
            guard let self, !self.isPaused else { return }
            self.microphoneQueue.async {
                let ratio = monoFormat.sampleRate / inputFormat.sampleRate
                let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio))
                guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: capacity) else { return }
                var supplied = false
                var conversionError: NSError?
                let status = converter.convert(to: monoBuffer, error: &conversionError) { _, inputStatus in
                    if supplied {
                        inputStatus.pointee = .noDataNow
                        return nil
                    }
                    supplied = true
                    inputStatus.pointee = .haveData
                    return buffer
                }
                guard status != .error, conversionError == nil else { return }
                self.applyAutomaticMicrophoneGain(to: monoBuffer)
                do { try self.microphoneFile?.write(from: monoBuffer) } catch { }
                self.latestMicrophoneLevel = Self.level(from: monoBuffer)
                self.publishLevels()
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            microphoneFile = nil
            microphoneEngine = nil
            throw CaptureError.couldNotStartMicrophone
        }
    }

    private func stopMicrophone() {
        microphoneEngine?.inputNode.removeTap(onBus: 0)
        microphoneEngine?.stop()
        microphoneEngine = nil
        microphoneFile = nil
        latestMicrophoneLevel = 0
        microphoneGain = 1
    }

    private func startSystemAudio(at url: URL) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.screenCaptureDenied
        }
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

        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 160_000
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CaptureError.screenCaptureDenied }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CaptureError.screenCaptureDenied }
        systemWriter = writer
        systemInput = input

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: systemQueue)
        do {
            try await stream.startCapture()
            self.stream = stream
        } catch {
            throw CaptureError.screenCaptureDenied
        }
    }

    private func publishLevels() {
        onLevels?(latestMicrophoneLevel, latestSystemLevel)
    }

    private static func level(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var peak: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            for frame in 0..<frames { peak = max(peak, abs(channels[channel][frame])) }
        }
        let decibels = peak > 0 ? 20 * log10(peak) : -60
        return normalizedLevel(decibels)
    }

    private static func normalizedLevel(_ decibels: Float) -> Float {
        // A linear amplitude meter makes normal speech look almost silent.
        // Map the useful speech range (-55...0 dB) to the visible range instead.
        guard decibels > -55 else { return 0 }
        return min(1, max(0, (decibels + 55) / 55))
    }

    /// The built-in microphone can arrive around 20–30 dB below ScreenCaptureKit's
    /// system-audio stream (especially when macOS Input volume is below 100%). Keep
    /// the original source separation, but bring ordinary speech to a useful level
    /// before writing/transcribing it. The gain follows speech peaks slowly upward
    /// and immediately downward, so a sudden loud sound cannot clip badly.
    private func applyAutomaticMicrophoneGain(to buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }

        var peak: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            for frame in 0..<frames {
                peak = max(peak, abs(channels[channel][frame]))
            }
        }

        // Do not turn room noise into full-scale audio. Once actual speech appears,
        // aim its short-term peak at -6 dBFS, capped at +18 dB of digital gain.
        if peak >= 0.01 {
            let requested = min(8, max(1, 0.5 / peak))
            microphoneGain = requested < microphoneGain
                ? requested
                : (microphoneGain * 0.9 + requested * 0.1)
        }

        for channel in 0..<Int(buffer.format.channelCount) {
            for frame in 0..<frames {
                channels[channel][frame] = min(0.98, max(-0.98, channels[channel][frame] * microphoneGain))
            }
        }
    }

    /// Reads a ScreenCaptureKit audio buffer using its real ASBD/AudioBufferList.
    /// System audio is commonly non-interleaved, so treating the stack's first
    /// AudioBuffer as the whole signal makes the meter appear stuck on some Macs.
    private static func level(from sampleBuffer: CMSampleBuffer) -> Float {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description) else {
            return 0
        }
        let asbd = streamDescription.pointee
        let channels = Int(asbd.mChannelsPerFrame)
        let bits = Int(asbd.mBitsPerChannel)
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isSigned = asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0
        let bufferCount = nonInterleaved ? channels : 1
        guard asbd.mFormatID == kAudioFormatLinearPCM, channels > 0, bufferCount > 0 else { return 0 }

        let bytesPerSample = channels > 0 && asbd.mBytesPerFrame > 0
            ? Int(asbd.mBytesPerFrame) / (nonInterleaved ? 1 : channels)
            : (bits + 7) / 8
        guard (isFloat && bits == 32 && bytesPerSample == 4)
                || (!isFloat && isSigned && [2, 3, 4].contains(bytesPerSample)) else { return 0 }

        let list = AudioBufferList.allocate(maximumBuffers: bufferCount)
        defer { free(list.unsafeMutablePointer) }
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: list.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: bufferCount),
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, blockBuffer != nil else { return 0 }

        return withExtendedLifetime(blockBuffer) {
            var peak: Float = 0
            for audioBuffer in list {
                guard let data = audioBuffer.mData else { continue }
                let sampleCount = Int(audioBuffer.mDataByteSize) / bytesPerSample
                let raw = UnsafeRawPointer(data)
                for index in 0..<sampleCount {
                    let offset = index * bytesPerSample
                    let value: Float
                    if isFloat {
                        value = abs(raw.loadUnaligned(fromByteOffset: offset, as: Float.self))
                    } else if bytesPerSample == 2 {
                        value = abs(Float(raw.loadUnaligned(fromByteOffset: offset, as: Int16.self)) / 32_768)
                    } else if bytesPerSample == 3 {
                        let b = raw.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
                        var integer = Int32(b[0]) | Int32(b[1]) << 8 | Int32(b[2]) << 16
                        if integer & 0x0080_0000 != 0 { integer |= ~0x00FF_FFFF }
                        value = abs(Float(integer) / 8_388_608)
                    } else {
                        value = abs(Float(raw.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2_147_483_648)
                    }
                    peak = max(peak, value)
                }
            }
            let decibels = peak > 0 ? 20 * log10(peak) : -60
            return normalizedLevel(decibels)
        }
    }
}

extension AudioCaptureService: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, !isPaused else { return }
        if !systemSessionStarted {
            systemWriter?.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
            systemSessionStarted = true
        }
        if systemInput?.isReadyForMoreMediaData == true {
            systemInput?.append(sampleBuffer)
        }

        latestSystemLevel = Self.level(from: sampleBuffer)
        publishLevels()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { }
}
