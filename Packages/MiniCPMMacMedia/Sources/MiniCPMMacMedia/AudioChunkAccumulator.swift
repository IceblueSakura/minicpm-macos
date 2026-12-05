import Foundation

/// Accumulates one-second mono 16 kHz units, independent of tap buffer boundaries.
struct AudioChunkAccumulator {
    static let framesPerUnit = 16_000
    private static let bytesPerUnit = framesPerUnit * MemoryLayout<Int16>.size

    private var partial = Data()
    private(set) var rms: Double = 0
    private let computesRMS: Bool
    var isMuted = false {
        didSet {
            if isMuted { reset() }
        }
    }

    init(computesRMS: Bool = true) {
        self.computesRMS = computesRMS
        partial.reserveCapacity(Self.bytesPerUnit)
    }

    mutating func append(_ samples: UnsafeBufferPointer<Int16>) -> [Data] {
        guard !isMuted, samples.baseAddress != nil, !samples.isEmpty else { return [] }
        if computesRMS { rms = PCM16Codec.rms(samples) }
        return appendRawInt16(UnsafeRawBufferPointer(samples))
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) -> [Data] {
        guard !isMuted, !samples.isEmpty else { return [] }
        return withUnsafeTemporaryAllocation(of: Int16.self, capacity: samples.count) { int16Buf in
            guard let dst = int16Buf.baseAddress else { return [] }
            PCM16Codec.quantize(samples, into: dst)
            let buffer = UnsafeBufferPointer(int16Buf)
            if computesRMS { rms = PCM16Codec.rms(buffer) }
            return appendRawInt16(UnsafeRawBufferPointer(buffer))
        }
    }

    mutating func reset() {
        partial.removeAll(keepingCapacity: true)
        rms = 0
    }

    /// Seeds partial PCM16LE bytes (used when unmuted live recording splits off at a mute boundary).
    mutating func seedPartial(_ data: Data) {
        guard !data.isEmpty else { return }
        partial.append(data)
    }

    func peekPartial() -> Data { partial }

    /// The recording can end between units; this tail must never be sent to the Helper.
    mutating func takeTail() -> Data {
        var tail = Data()
        swap(&tail, &partial)
        partial.reserveCapacity(Self.bytesPerUnit)
        return tail
    }

    private mutating func appendRawInt16(_ raw: UnsafeRawBufferPointer) -> [Data] {
        var chunks: [Data] = []
        var offset = 0
        let totalBytes = raw.count
        while offset < totalBytes {
            let needed = Self.bytesPerUnit - partial.count
            let take = min(needed, totalBytes - offset)
            if let base = raw.baseAddress {
                partial.append(base.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: take)
            }
            offset += take
            if partial.count == Self.bytesPerUnit {
                chunks.append(partial)
                partial = Data()
                partial.reserveCapacity(Self.bytesPerUnit)
            }
        }
        return chunks
    }
}
