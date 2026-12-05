import CoreAudio
import Foundation
import MiniCPMDuplexCore
import Testing
@testable import MiniCPMMacMedia

@MainActor
@Suite("MiniCPMMacMedia Route & I5/I9 Storage Guarantees")
struct MacMediaTests {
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

        let recorder = DualTrackRecorder(baseDirectory: dir)
        try recorder.begin(isTemporary: true)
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
}
