import Foundation

/// Convert host timestamps to frames at a common rate before passing them here.
/// Feed the same pause intervals to both writers and preserve gaps in the outputs.
struct CaptureTimeline {
    struct Slice: Equatable {
        let source: Range<Int64>
        let destination: Range<Int64>
    }

    let start: Int64
    private(set) var pauses: [Range<Int64>] = []
    private(set) var pausedAt: Int64?
    private(set) var stoppedAt: Int64?

    mutating func setPaused(_ paused: Bool, at tick: Int64) {
        guard stoppedAt == nil else { return }
        if paused {
            guard pausedAt == nil else { return }
            pausedAt = max(tick, pauses.last?.upperBound ?? start)
        } else if let pausedAt {
            let resumeAt = max(tick, pausedAt)
            pauses.append(pausedAt..<resumeAt)
            self.pausedAt = nil
        }
    }

    mutating func stop(at tick: Int64) {
        guard stoppedAt == nil else { return }
        stoppedAt = max(tick, pausedAt ?? pauses.last?.upperBound ?? start)
    }

    var finalFrameCount: Int64? {
        stoppedAt.map { activeFrame(at: $0) }
    }

    func slices(for buffer: Range<Int64>, committingThrough watermark: Int64) -> [Slice] {
        let end = min(buffer.upperBound, watermark, stoppedAt ?? .max, pausedAt ?? .max)
        var cursor = max(buffer.lowerBound, start)
        guard cursor < end else { return [] }
        var result: [Slice] = []

        func appendSlice(endingAt boundary: Int64) {
            guard cursor < boundary else { return }
            let destination = activeFrame(at: cursor)
            result.append(Slice(
                source: (cursor - buffer.lowerBound)..<(boundary - buffer.lowerBound),
                destination: destination..<(destination + boundary - cursor)
            ))
        }

        for pause in pauses {
            guard cursor < end, pause.lowerBound < end else { break }
            if pause.upperBound <= cursor { continue }
            appendSlice(endingAt: pause.lowerBound)
            cursor = max(cursor, pause.upperBound)
        }
        appendSlice(endingAt: end)
        return result
    }

    private func activeFrame(at tick: Int64) -> Int64 {
        let finished = pauses.reduce(Int64(0)) {
            $0 + max(0, min(tick, $1.upperBound) - $1.lowerBound)
        }
        let open = pausedAt.map { max(0, tick - $0) } ?? 0
        return tick - start - finished - open
    }
}
