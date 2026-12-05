import Foundation

/// The render thread and the main actor share this queue. All mutable state is lock-protected.
final class PlaybackRingBuffer: @unchecked Sendable {
    typealias Advance = (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)
    private struct Unit: Hashable { let seq: UInt64; let epoch: UInt64 }
    private struct Segment {
        let unit: Unit
        let pcm16le: Data
        var cursorBytes = 0
        var cumulativeUnitFrames: UInt64 = 0
    }

    private let lock = NSLock()
    private var segments: [Segment] = []
    private var head = 0
    private var unitFrames: [Unit: UInt64] = [:]
    private var pendingAdvances: [Advance] = []
    private var lastRendered: Advance?
    private var modelLevel = 0.0
    private var recordedPCM: Data?
    private let silence = Data(repeating: 0, count: 4096)

    init(recordsPlayback: Bool = false) {
        recordedPCM = recordsPlayback ? Data() : nil
        recordedPCM?.reserveCapacity(8192)
    }

    func enqueue(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64) {
        guard !pcm24k.isEmpty, pcm24k.count.isMultiple(of: 2) else { return }
        lock.withLock {
            // Reclaim consumed segments on the producer, not on the render thread.
            if head == segments.count {
                segments.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 32, head >= segments.count / 2 {
                segments.removeFirst(head)
                head = 0
            }
            segments.append(Segment(unit: Unit(seq: unitSeq, epoch: epoch), pcm16le: pcm24k))
        }
    }

    func renderInto(_ outSamples: UnsafeMutablePointer<Float>, frameCount: Int) -> (rms: Double, advanced: Advance?) {
        lock.withLock {
            var written = 0
            var squares = 0.0
            var advanced: Advance?
            while written < frameCount, head < segments.count {
                let pcm = segments[head].pcm16le
                let unit = segments[head].unit
                let cursor = segments[head].cursorBytes
                let frames = min(frameCount - written, (pcm.count - cursor) / 2)
                pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    for i in 0..<frames {
                        let bits = bytes.loadUnaligned(fromByteOffset: cursor + i * 2, as: Int16.self)
                        let value = Float(Int16(littleEndian: bits)) / 32_768
                        outSamples[written + i] = value
                        squares += Double(value) * Double(value)
                    }
                    if recordedPCM != nil {
                        recordedPCM?.append(contentsOf: bytes[cursor..<(cursor + frames * 2)])
                    }
                }
                let cumulative = (unitFrames[unit] ?? 0) + UInt64(frames)
                segments[head].cursorBytes += frames * 2
                segments[head].cumulativeUnitFrames = cumulative
                unitFrames[unit] = segments[head].cumulativeUnitFrames
                if segments[head].cursorBytes == pcm.count { head += 1 }
                written += frames

                let position: Advance = (unit.seq, unit.epoch, cumulative)
                lastRendered = position
                advanced = position
                // The Helper cannot ack a later unit before acking the end of an earlier one.
                if let last = pendingAdvances.last, last.unitSeq == unit.seq, last.epoch == unit.epoch {
                    pendingAdvances[pendingAdvances.count - 1] = position
                } else {
                    pendingAdvances.append(position)
                }
            }
            if written < frameCount {
                outSamples.advanced(by: written).update(repeating: 0, count: frameCount - written)
                if recordedPCM != nil {
                    var remaining = (frameCount - written) * 2
                    while remaining > 0 {
                        let count = min(remaining, silence.count)
                        recordedPCM?.append(contentsOf: silence.prefix(count))
                        remaining -= count
                    }
                }
            }
            modelLevel = frameCount > 0 ? (squares / Double(frameCount)).squareRoot() : 0
            return (modelLevel, advanced)
        }
    }

    /// Clears queued audio without discarding any unreported render acknowledgements.
    func flush() -> Advance? {
        lock.withLock {
            segments.removeAll(keepingCapacity: true)
            head = 0
            modelLevel = 0
            defer { lastRendered = nil }
            return lastRendered
        }
    }

    func drain() -> (rms: Double, advances: [Advance], recording: Data?) {
        lock.withLock {
            let output = (modelLevel, pendingAdvances, recordedPCM)
            pendingAdvances = []
            if recordedPCM != nil { recordedPCM = Data() }
            return output
        }
    }
}
