import Foundation

/// The render thread and the main actor share this queue. All mutable state is lock-protected.
final class PlaybackRingBuffer: @unchecked Sendable {
    typealias Advance = (unitSeq: UInt64, epoch: UInt64, playedFrames: UInt64)
    private struct Unit: Hashable { let seq: UInt64; let epoch: UInt64 }
    private struct Segment {
        let unit: Unit
        let pcm16le: Data
        var cursorBytes = 0
    }

    private let lock = NSLock()
    private var segments: [Segment] = []
    private var head = 0
    private var currentUnit: Unit?
    private var currentUnitFrames: UInt64 = 0
    private var pendingAdvances: [Advance] = []
    private var lastRendered: Advance?
    private var modelLevel = 0.0
    private var recordedPCM: Data?
    private var recordedSilenceFrames = 0

    init(recordsPlayback: Bool = false) {
        if recordsPlayback {
            var data = Data()
            data.reserveCapacity(8192)
            recordedPCM = data
        }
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
                    squares += PCM16Codec.decodeLE(bytes, byteOffset: cursor, into: outSamples.advanced(by: written), frameCount: frames)
                    if recordedPCM != nil {
                        if recordedSilenceFrames > 0 {
                            recordedPCM?.append(Data(count: recordedSilenceFrames * 2))
                            recordedSilenceFrames = 0
                        }
                        recordedPCM?.append(contentsOf: bytes[cursor..<(cursor + frames * 2)])
                    }
                }
                if currentUnit != unit {
                    currentUnit = unit
                    currentUnitFrames = 0
                }
                currentUnitFrames += UInt64(frames)
                let cumulative = currentUnitFrames
                segments[head].cursorBytes += frames * 2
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
                let remainingFrames = frameCount - written
                outSamples.advanced(by: written).update(repeating: 0, count: remainingFrames)
                if recordedPCM != nil {
                    recordedSilenceFrames += remainingFrames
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
            currentUnit = nil
            currentUnitFrames = 0
            modelLevel = 0
            defer { lastRendered = nil }
            return lastRendered
        }
    }

    func drain() -> (rms: Double, advances: [Advance], recording: Data?) {
        lock.withLock {
            let advances = pendingAdvances
            pendingAdvances.removeAll(keepingCapacity: true)
            var drainedPCM: Data?
            if var pcm = recordedPCM {
                if recordedSilenceFrames > 0 {
                    pcm.append(Data(count: recordedSilenceFrames * 2))
                    recordedSilenceFrames = 0
                }
                drainedPCM = pcm
                pcm.removeAll(keepingCapacity: true)
                recordedPCM = pcm
            }
            return (modelLevel, advances, drainedPCM)
        }
    }
}
