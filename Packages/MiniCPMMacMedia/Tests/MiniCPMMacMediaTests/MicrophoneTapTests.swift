import AVFoundation
import Foundation
import Testing
@testable import MiniCPMMacMedia

@Test("Native Float32 stereo at 48 kHz downmixes to one second of mono PCM16LE at 16 kHz")
func testNativeTapConversion() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let tap = try #require(MicrophoneTap(format: format, muted: false, recordsMicrophone: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
    let channels = try #require(buffer.floatChannelData)
    buffer.frameLength = 4800
    channels[0].update(repeating: 0.25, count: 4800)
    channels[1].update(repeating: 0.25, count: 4800)
    let native = AVReadOnlyAudioPCMBuffer(copying: buffer)

    for _ in 0..<11 { tap.receive(native) }
    let captured = tap.drain()
    #expect(captured.live.map(\.count) == [32_000])
    #expect(captured.rms > 0.20 && captured.rms < 0.50)
    #expect(captured.recording.isEmpty)
}
