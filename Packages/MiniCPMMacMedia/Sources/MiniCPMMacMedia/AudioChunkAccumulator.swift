import Foundation

/// Accumulates one-second mono 16 kHz units, independent of tap buffer boundaries.
struct AudioChunkAccumulator {
    static let framesPerUnit = 16_000
    private static let bytesPerUnit = framesPerUnit * MemoryLayout<Int16>.size

    private var partial = Data()
    private(set) var rms: Double = 0
    var isMuted = false {
        didSet {
            if isMuted { reset() }
        }
    }

    mutating func append(_ samples: UnsafeBufferPointer<Int16>) -> [Data] {
        append(count: samples.count) { samples[$0] }
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) -> [Data] {
        append(count: samples.count) {
            let sample = samples[$0]
            let normalized = sample.isFinite ? min(1, max(-1, sample)) : 0
            return Int16(clamping: Int((normalized * 32_768).rounded()))
        }
    }

    mutating func reset() {
        partial.removeAll(keepingCapacity: true)
        rms = 0
    }

    /// The recording can end between units; this tail must never be sent to the Helper.
    mutating func takeTail() -> Data {
        defer { partial = Data() }
        return partial
    }

    private mutating func append(count: Int, sampleAt: (Int) -> Int16) -> [Data] {
        guard !isMuted, count > 0 else { return [] }
        var chunks: [Data] = []
        var squares = 0.0
        for index in 0..<count {
            let sample = sampleAt(index)
            let normalized = Double(sample) / 32_768
            squares += normalized * normalized
            var littleEndian = sample.littleEndian
            withUnsafeBytes(of: &littleEndian) { partial.append(contentsOf: $0) }
            if partial.count == Self.bytesPerUnit {
                chunks.append(partial)
                partial = Data()
            }
        }
        rms = (squares / Double(count)).squareRoot()
        return chunks
    }
}
