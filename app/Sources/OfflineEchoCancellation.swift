import Accelerate
@preconcurrency import AVFoundation
import Darwin
import Foundation

enum OfflineEchoCancellation {
    private static let rate = 16_000
    private static let latency = 256
    private static let maxSeconds = 1_800

    private typealias Create = @convention(c) (UnsafePointer<CChar>) -> OpaquePointer?
    private typealias ProcessAudio = @convention(c) (
        OpaquePointer, UnsafePointer<Float>, UnsafePointer<Float>, Int32, UnsafeMutablePointer<Float>
    ) -> Int32
    private typealias Free = @convention(c) (OpaquePointer) -> Void

    enum Failure: Error { case runtime, input, processing }

    /// Runs only after capture has stopped. An inconclusive estimate leaves the raw mic available.
    static func prepare(in directory: URL, resources: URL) throws -> URL? {
        let raw = MeetingAudioFiles.microphone(in: directory)
        let system = MeetingAudioFiles.system(in: directory)
        let mic = try monoSamples(raw)
        let ref = try monoSamples(system)
        guard let delay = estimateDelay(mic: mic, ref: ref) else { return nil }
        let runtime = resources.appendingPathComponent("LocalVQE", isDirectory: true)
        let library = runtime.appendingPathComponent("liblocalvqe.0.dylib")
        let weights = runtime.appendingPathComponent("localvqe-v1.4-aec-200K-f32.gguf")
        guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else { throw Failure.runtime }
        defer { dlclose(handle) }
        guard let newSymbol = dlsym(handle, "localvqe_new"),
              let processSymbol = dlsym(handle, "localvqe_process_f32"),
              let freeSymbol = dlsym(handle, "localvqe_free") else { throw Failure.runtime }
        let create = unsafeBitCast(newSymbol, to: Create.self)
        let process = unsafeBitCast(processSymbol, to: ProcessAudio.self)
        let free = unsafeBitCast(freeSymbol, to: Free.self)
        guard let context = weights.path.withCString({ create($0) }) else { throw Failure.runtime }
        defer { free(context) }

        // Make estimated delay causal for the model only. The raw reference and
        // the presentation timeline keep their original timestamps.
        let referenceShift = delay - rate / 50
        let paddedCount = ((mic.count + latency + 255) / 256) * 256
        var reference = [Float](repeating: 0, count: paddedCount)
        for index in 0..<mic.count {
            let source = index - referenceShift
            if ref.indices.contains(source) { reference[index] = ref[source] }
        }
        var input = mic
        input.append(contentsOf: repeatElement(0, count: paddedCount - mic.count))
        var result = [Float](repeating: 0, count: paddedCount)
        let status = result.withUnsafeMutableBufferPointer {
            process(context, input, reference, Int32(paddedCount), $0.baseAddress!)
        }
        let cleaned = result[latency..<(latency + mic.count)]
        guard status == 0, cleaned.allSatisfy(\.isFinite) else { throw Failure.processing }

        let destination = directory.appendingPathComponent("microphone-clean.caf")
        let staging = directory.appendingPathComponent("microphone-clean-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(cleaned, to: staging)
        if rename(staging.path, destination.path) != 0 { throw Failure.processing }
        return destination
    }

    private static func monoSamples(_ source: URL) throws -> [Float] {
        let original = try AVAudioFile(forReading: source)
        let seconds = Double(original.length) / original.fileFormat.sampleRate
        guard seconds.isFinite, seconds > 0, seconds <= Double(maxSeconds) else { throw Failure.input }
        var samples: [Float] = []
        samples.reserveCapacity(Int(seconds * Double(rate)) + 256)
        try MonoAudio.convert(source) { buffer in
            guard let values = buffer.floatChannelData?[0] else { throw Failure.input }
            samples.append(contentsOf: UnsafeBufferPointer(start: values, count: Int(buffer.frameLength)))
        }
        return samples
    }

    private static func write(_ samples: ArraySlice<Float>, to url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384),
              let target = buffer.floatChannelData?[0] else { throw Failure.processing }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for start in stride(from: samples.startIndex, to: samples.endIndex, by: Int(buffer.frameCapacity)) {
            let count = min(Int(buffer.frameCapacity), samples.endIndex - start)
            samples[start..<(start + count)].withUnsafeBufferPointer {
                target.update(from: $0.baseAddress!, count: count)
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
    }

    private static func estimateDelay(mic: [Float], ref: [Float]) -> Int? {
        // Average groups before decimation, then correlate first differences
        // with normalized windows. Demand agreement across independent windows.
        let factor = 8
        let subRate = rate / factor
        let radius = 800 * subRate / 1_000
        let count = subRate
        let refEnd = min(ref.count, rate * 180)
        let micEnd = min(mic.count, rate * 180)
        func derivative(_ signal: [Float], end: Int) -> [Float] {
            guard end >= factor else { return [] }
            var previous: Float = 0
            return stride(from: 0, through: end - factor, by: factor).map { index in
                let sum = signal[index..<(index + factor)].reduce(0, +)
                defer { previous = sum }
                return (sum - previous) / Float(factor)
            }
        }
        let x = derivative(ref, end: refEnd)
        let y = derivative(mic, end: micEnd)
        let end = min(x.count, y.count) - count - radius
        guard end >= radius else { return nil }

        var candidates: [Int] = []
        for start in stride(from: radius, through: end, by: count) {
            let micWindow = Array(y[start..<(start + count)])
            let micEnergy = micWindow.reduce(Float(0)) { $0 + $1*$1 }
            guard micEnergy > 1e-6 else { continue }
            let refWindow = Array(x[(start-radius)..<(start+radius+count)])
            var sums = [Float](repeating: 0, count: refWindow.count + 1)
            for i in refWindow.indices { sums[i+1] = sums[i] + refWindow[i]*refWindow[i] }
            let positions = 2 * radius + 1
            var correlations = [Float](repeating: 0, count: positions)
            vDSP_conv(refWindow, 1, micWindow, 1, &correlations, 1, vDSP_Length(positions), vDSP_Length(count))
            let normalized = correlations.indices.map { index in
                let refEnergy = sums[index + count] - sums[index]
                return refEnergy > 1e-5 ? abs(correlations[index]) / sqrt(refEnergy*micEnergy) : 0
            }
            if let strongest = normalized.indices.max(by: { normalized[$0] < normalized[$1] }),
               normalized[strongest] >= 0.35 {
                candidates.append(radius - strongest)
            }
        }
        guard let strongestCluster = candidates.max(by: { first, second in
            candidates.filter { abs($0 - first) <= 8 }.count <
                candidates.filter { abs($0 - second) <= 8 }.count
        }) else { return nil }
        let cluster = candidates.filter { abs($0 - strongestCluster) <= 8 }.sorted()
        guard cluster.count >= 3, cluster.count * 2 > candidates.count else { return nil }
        return factor * cluster[cluster.count / 2]
    }
}
