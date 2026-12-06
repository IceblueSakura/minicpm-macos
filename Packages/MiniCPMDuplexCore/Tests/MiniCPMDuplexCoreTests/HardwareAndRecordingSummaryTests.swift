import Foundation
import Testing
@testable import MiniCPMDuplexCore

@Suite("Host hardware and recording summaries")
struct HardwareAndRecordingSummaryTests {
    @Test(arguments: [DevicePowerSource.acPower, .battery(percent: 82), .battery(percent: nil), .unknown])
    func compactSignatureReflectsPowerSource(_ power: DevicePowerSource) {
        let profile = DeviceHardwareProfile(chipName: "Apple M5", physicalMemoryBytes: 32 << 30,
                                            acceleratorLabel: "Metal", powerSource: power)
        let expected: String = switch power {
        case .acPower: "插电"
        case .battery(82): "电池 82%"
        case .battery: "电池"
        case .unknown: "供电未知"
        }
        let locale = Locale(identifier: "en_US_POSIX")
        #expect(profile.compactDescription(locale: locale) == "Apple M5 · 32 GiB · Metal · \(expected)")
        #expect(profile.compactDescription(includesUnifiedMemoryLabel: true, locale: locale) == "Apple M5 · 32 GiB 统一内存 · Metal · \(expected)")
    }

    @Test func recordingSummaryRoundTripsAndRemainsOptionalForLegacyJSON() throws {
        let summary = LiveSessionSummary(firstAudioMs: 310, kvPeakUsed: 1_240, totalUnits: 36, unitTotalP50Ms: 312)
        let recording = DualTrackRecordingRef(userTrackFilename: "user-16k.pcm", modelTrackFilename: "model-24k.pcm",
                                              durationSeconds: 36, summary: summary)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let encoded = try encoder.encode(recording)
        #expect(try decoder.decode(DualTrackRecordingRef.self, from: encoded) == recording)

        let legacy = Data("""
        {"id":"\(recording.id)","userTrackFilename":"user-16k.pcm","modelTrackFilename":"model-24k.pcm","durationSeconds":36}
        """.utf8)
        let decoded = try decoder.decode(DualTrackRecordingRef.self, from: legacy)
        #expect(decoded.id == recording.id && decoded.durationSeconds == recording.durationSeconds && decoded.summary == nil)
        let reencoded = try encoder.encode(decoded)
        #expect(!String(decoding: reencoded, as: UTF8.self).contains("\"summary\""))
        #expect(try decoder.decode(DualTrackRecordingRef.self, from: reencoded) == decoded)
    }
}
