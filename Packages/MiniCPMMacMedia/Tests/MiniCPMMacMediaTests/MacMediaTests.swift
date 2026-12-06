import CoreAudio
import CoreGraphics
import Foundation
import ImageIO
import MiniCPMDuplexCore
import Testing
import UniformTypeIdentifiers
@testable import MiniCPMMacMedia

@MainActor
@Suite("MiniCPMMacMedia Route & I5/I9 Storage Guarantees")
struct MacMediaTests {
    @Test("Screen frame JPEG caps both resolution and byte count in memory")
    func testBoundedScreenJPEG() throws {
        let context = try #require(CGContext(data: nil, width: 1920, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1920, height: 960))
        let image = try #require(context.makeImage())

        let jpeg = try ScreenFrameCapture.encodeBoundedJPEG(image)
        #expect(jpeg.count <= 4 * 1024 * 1024)
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 1600 && decoded.height == 800)

        let compressed = try ScreenFrameCapture.encodeBoundedJPEG(image, maxBytes: 2048)
        #expect(jpeg.count > 2048 && compressed.count <= 2048)
        let compressedSource = try #require(CGImageSourceCreateWithData(compressed as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(compressedSource, 0, nil) != nil)
        #expect(throws: ScreenFrameCapture.CaptureError.byteLimitTooSmall) {
            try ScreenFrameCapture.encodeBoundedJPEG(image, maxBytes: 1)
        }
    }

    @Test("L3 route classification distinguishes private headphones from speakers")
    func testRouteClassification() {
        #expect(CoreAudioRouteInspector.classify(name: "AirPods Pro", transportType: kAudioDeviceTransportTypeBluetooth) == .privateHeadphones)
        #expect(CoreAudioRouteInspector.classify(name: "MacBook Pro Speakers", transportType: kAudioDeviceTransportTypeBuiltIn) == .builtInSpeaker)
        #expect(AudioRouteTransition.classify(from: .privateHeadphones, to: .builtInSpeaker) == .privateToPublic(from: .privateHeadphones, to: .builtInSpeaker))
        #expect(AudioRouteTransition.classify(from: .builtInSpeaker, to: .privateHeadphones) == .publicToPrivate(from: .builtInSpeaker, to: .privateHeadphones))
    }

    @Test("I5 temporary recording physically creates zero files on disk")
    func testI5TemporaryBypass() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minicpm-media-i5-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DualTrackRecorder(baseDirectory: dir.appendingPathComponent("Recordings"),
                                         conversationsDirectory: dir.appendingPathComponent("Conversations"))
        try recorder.begin(isTemporary: true, conversationID: UUID(), sessionID: UUID())
        recorder.appendUserPCM16k(Data(repeating: 1, count: 640))
        recorder.appendModelPCM24k(Data(repeating: 2, count: 960))
        let ref = recorder.finalize()

        #expect(ref == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("I9 ordinary recording writes and safely reclaims dual-track files, rejecting traversal")
    func testI9OrdinaryRecordAndReclaim() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minicpm-media-i9-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DualTrackRecorder(baseDirectory: dir)
        try recorder.begin(isTemporary: false)
        recorder.appendUserPCM16k(Data(repeating: 3, count: 640))
        recorder.appendModelPCM24k(Data(repeating: 4, count: 960))
        let ref = try #require(recorder.finalize())

        let userURL = dir.appendingPathComponent(ref.userTrackFilename)
        let modelURL = dir.appendingPathComponent(ref.modelTrackFilename)
        #expect(FileManager.default.fileExists(atPath: userURL.path))
        #expect(FileManager.default.fileExists(atPath: modelURL.path))

        recorder.reclaim(ref)
        #expect(!FileManager.default.fileExists(atPath: userURL.path))
        #expect(!FileManager.default.fileExists(atPath: modelURL.path))

        #expect(throws: RecordingStorageError.invalidFilename) {
            try DualTrackRecorder.validateRelativeFilename("../escape.pcm")
        }
        #expect(throws: RecordingStorageError.invalidFilename) {
            try DualTrackRecorder.validateRelativeFilename("/etc/passwd")
        }
    }

    @Test func workspaceTracksAreScopedByCallAndReadableByThePlayer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minicpm-media-workspace-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Conversations")
        let legacy = dir.appendingPathComponent("Recordings")
        let recorder = DualTrackRecorder(baseDirectory: legacy, conversationsDirectory: workspace)
        let persistence = ConversationPersistenceStore(directory: workspace)
        let conversation = UUID()
        let first = UUID()
        let second = UUID()
        let voiced = Data([0, 0x40, 0, 0x80])
        let silence = Data(repeating: 0, count: 4)

        try recorder.begin(isTemporary: false, conversationID: conversation, sessionID: first)
        recorder.appendUserPCM16k(voiced)
        recorder.pause()
        recorder.resume()
        recorder.appendModelPCM24k(silence)
        let a = try #require(recorder.finalize())
        try recorder.begin(isTemporary: false, conversationID: conversation, sessionID: second)
        recorder.appendUserPCM16k(silence)
        recorder.appendModelPCM24k(voiced)
        let b = try #require(recorder.finalize())

        #expect(a.id == first && b.id == second && a.conversationID == conversation && b.conversationID == conversation)
        let sessionA = try #require(persistence.sessionDirectory(conversationID: conversation, sessionID: first))
        let sessionB = try #require(persistence.sessionDirectory(conversationID: conversation, sessionID: second))
        #expect(try Data(contentsOf: sessionA.appendingPathComponent("user-16k.pcm")) == voiced)
        #expect(try Data(contentsOf: sessionA.appendingPathComponent("model-24k.pcm")) == silence)
        #expect(try Data(contentsOf: sessionB.appendingPathComponent("user-16k.pcm")) == silence)
        #expect(try Data(contentsOf: sessionB.appendingPathComponent("model-24k.pcm")) == voiced)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))

        let player = DualTrackAudioPlayer(recordingsDirectory: legacy, conversationsDirectory: workspace)
        let peaksA = try #require(player.waveformSamples(for: a, barCount: 1).first)
        let peaksB = try #require(player.waveformSamples(for: b, barCount: 1).first)
        #expect(peaksA.you > 0 && peaksA.model == 0 && peaksB.you == 0 && peaksB.model > 0)
        try persistence.deleteWorkspace(id: conversation)
        #expect(!FileManager.default.fileExists(atPath: sessionA.path) && !FileManager.default.fileExists(atPath: sessionB.path))
    }

    @Test("Capture assembles exact PCM16LE units across Float32 and Int16 buffers")
    func testAudioChunkingAndLevel() throws {
        var input = AudioChunkAccumulator()
        let first = [Float](repeating: 0.5, count: 15_999).withUnsafeBufferPointer { input.append($0) }
        #expect(first.isEmpty)
        #expect(input.rms == 0.5)
        let second = [Int16.min, 0].withUnsafeBufferPointer { input.append($0) }
        let chunk = try #require(second.first)
        #expect(second.count == 1)
        #expect(chunk.count == 32_000)
        #expect(chunk.prefix(2) == Data([0, 0x40]))
        #expect(chunk.suffix(2) == Data([0, 0x80]))
        #expect(input.rms == 0.5.squareRoot())
        let next = [Int16](repeating: 1, count: 15_999).withUnsafeBufferPointer { input.append($0) }
        #expect(next.first?.prefix(4) == Data([0, 0, 1, 0]))
    }

    @Test("Muting drops pending microphone samples and silences the meter")
    func testMuteDropsPartialCapture() {
        var input = AudioChunkAccumulator()
        _ = [Int16.max].withUnsafeBufferPointer { input.append($0) }
        input.isMuted = true
        let muted = [Float](repeating: 1, count: 16_000).withUnsafeBufferPointer { input.append($0) }
        #expect(muted.isEmpty)
        #expect(input.rms == 0)
        input.isMuted = false
        let resumed = [Int16](repeating: 0, count: 15_999).withUnsafeBufferPointer { input.append($0) }
        #expect(resumed.isEmpty)
        let chunk = [Int16(0)].withUnsafeBufferPointer { input.append($0) }.first
        #expect(chunk == Data(repeating: 0, count: 32_000))
    }

    @Test("A render spanning segments and units accounts for every earlier unit before advancing")
    func testPlaybackFramesAndOrder() {
        let ring = PlaybackRingBuffer(recordsPlayback: true)
        ring.enqueue(Data([0, 0x40, 0, 0x80]), unitSeq: 7, epoch: 3)
        ring.enqueue(Data([0, 0x40]), unitSeq: 7, epoch: 3)
        ring.enqueue(Data([0, 0x80]), unitSeq: 8, epoch: 3)
        var samples = [Float](repeating: 1, count: 5)
        let first = samples.withUnsafeMutableBufferPointer { ring.renderInto($0.baseAddress!, frameCount: 1) }
        #expect(first.rms == 0.5)
        #expect(first.advanced?.playedFrames == 1)
        let second = samples.withUnsafeMutableBufferPointer { ring.renderInto($0.baseAddress!, frameCount: $0.count) }
        #expect(samples == [-1, 0.5, -1, 0, 0])
        #expect(second.advanced?.unitSeq == 8)
        #expect(second.advanced?.epoch == 3)
        #expect(second.advanced?.playedFrames == 1)
        let output = ring.drain()
        #expect(output.advances.map(\.unitSeq) == [7, 8])
        #expect(output.advances.map(\.playedFrames) == [3, 1])
        #expect(output.recording == Data([0, 0x40, 0, 0x80, 0, 0x40, 0, 0x80, 0, 0, 0, 0]))
    }

    @Test("Flush returns the actual playback head and drops all unplayed samples")
    func testPlaybackFlush() {
        let ring = PlaybackRingBuffer()
        ring.enqueue(Data(repeating: 0x40, count: 8), unitSeq: 2, epoch: 9)
        ring.enqueue(Data(repeating: 0x40, count: 4), unitSeq: 3, epoch: 9)
        var samples = [Float](repeating: 1, count: 2)
        _ = samples.withUnsafeMutableBufferPointer { ring.renderInto($0.baseAddress!, frameCount: $0.count) }
        let final = ring.flush()
        #expect(final?.unitSeq == 2)
        #expect(final?.epoch == 9)
        #expect(final?.playedFrames == 2)
        let next = samples.withUnsafeMutableBufferPointer { ring.renderInto($0.baseAddress!, frameCount: $0.count) }
        #expect(samples == [0, 0])
        #expect(next.advanced == nil)
        #expect(ring.flush() == nil)
        ring.enqueue(Data([1, 0]), unitSeq: 2, epoch: 10)
        let newEpoch = samples.withUnsafeMutableBufferPointer { ring.renderInto($0.baseAddress!, frameCount: $0.count) }
        #expect(newEpoch.advanced?.epoch == 10)
        #expect(newEpoch.advanced?.playedFrames == 1)
    }

    @Test("Temporary recording leaves existing ordinary PCM and directory entries untouched")
    func testTemporaryDoesNotTouchExistingRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = DualTrackRecorder(baseDirectory: directory)
        try recorder.begin(isTemporary: false)
        let userBytes = Data([1, 2])
        let modelBytes = Data([3, 4])
        recorder.appendUserPCM16k(userBytes)
        recorder.appendModelPCM24k(modelBytes)
        let ordinary = try #require(recorder.finalize())

        try recorder.begin(isTemporary: true)
        recorder.appendUserPCM16k(Data([9, 9]))
        recorder.appendModelPCM24k(Data([9, 9]))
        #expect(recorder.finalize() == nil)
        #expect(try Data(contentsOf: directory.appendingPathComponent(ordinary.userTrackFilename)) == userBytes)
        #expect(try Data(contentsOf: directory.appendingPathComponent(ordinary.modelTrackFilename)) == modelBytes)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == [ordinary.userTrackFilename, ordinary.modelTrackFilename])
    }

    @Test("Reclaim ignores a corrupt ref or UUID mismatch and never removes a substituted directory")
    func testReclaimOnlyOwnedTrackFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = DualTrackRecorder(baseDirectory: directory)
        try recorder.begin(isTemporary: false)
        let ref = try #require(recorder.finalize())
        let user = directory.appendingPathComponent(ref.userTrackFilename)
        let model = directory.appendingPathComponent(ref.modelTrackFilename)

        recorder.reclaim(DualTrackRecordingRef(id: ref.id, userTrackFilename: ".", modelTrackFilename: ref.modelTrackFilename, durationSeconds: 1))
        recorder.reclaim(DualTrackRecordingRef(userTrackFilename: ref.userTrackFilename, modelTrackFilename: ref.modelTrackFilename, durationSeconds: 1))
        #expect(FileManager.default.fileExists(atPath: user.path))
        #expect(FileManager.default.fileExists(atPath: model.path))

        try FileManager.default.removeItem(at: user)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let unrelated = user.appendingPathComponent("unrelated")
        try Data([1]).write(to: unrelated)
        recorder.reclaim(ref)
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(!FileManager.default.fileExists(atPath: model.path))
    }

    @Test("Pause and resume keep the same dual-track recording files intact and provide replay samples")
    func testPauseResumeDualTrackRecordingAndWaveform() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("minicpm-media-pause-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let recorder = DualTrackRecorder(baseDirectory: dir)
        try recorder.begin(isTemporary: false)
        recorder.appendUserPCM16k(Data(repeating: 0x10, count: 640))
        recorder.appendModelPCM24k(Data(repeating: 0x20, count: 960))
        recorder.pause()
        #expect(recorder.hasActiveSession)

        recorder.resume()
        recorder.appendUserPCM16k(Data(repeating: 0x11, count: 640))
        recorder.appendModelPCM24k(Data(repeating: 0x21, count: 960))
        let ref = try #require(recorder.finalize())

        let userBytes = try Data(contentsOf: dir.appendingPathComponent(ref.userTrackFilename))
        let modelBytes = try Data(contentsOf: dir.appendingPathComponent(ref.modelTrackFilename))
        #expect(userBytes.count == 1280)
        #expect(modelBytes.count == 1920)
        #expect(userBytes.prefix(640) == Data(repeating: 0x10, count: 640))
        #expect(userBytes.suffix(640) == Data(repeating: 0x11, count: 640))

        let player = DualTrackAudioPlayer(recordingsDirectory: dir)
        let samples = player.waveformSamples(for: ref, barCount: 16)
        #expect(samples.count == 16)
        #expect(samples.contains { $0.you > 0 || $0.model > 0 })
    }

    @Test("PlaybackRingBuffer handles ring wrap-around and advance overflow cleanly")
    func testPlaybackRingWrapAroundAndOverflow() {
        let ring = PlaybackRingBuffer(recordsPlayback: true)
        for seq in 1...80 {
            ring.enqueue(Data([0x10, 0x20, 0x30, 0x40]), unitSeq: UInt64(seq), epoch: 1)
        }
        var out = [Float](repeating: 0, count: 160)
        _ = out.withUnsafeMutableBufferPointer { ring.renderInto($0.baseAddress!, frameCount: $0.count) }
        let drained = ring.drain()
        // Advance ring capacity is 64; overflow keeps the latest 64 sequential advances.
        #expect(drained.advances.count == 64)
        #expect(drained.advances.last?.unitSeq == 80)
        // Recording contains 160 rendered Int16 samples = 320 bytes.
        #expect(drained.recording?.count == 320)
    }
}
