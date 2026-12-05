import Foundation
import MiniCPMDuplexCore
import MiniCPMMacMedia

/// Standalone hardware probe CLI (`swift run --package-path Packages/MiniCPMMacMedia mac-media-probe`)
/// allowing rapid macOS CoreAudio / VoiceProcessingIO inspection without opening Xcode.
let output = CoreAudioRouteInspector.currentDefaultOutput()
print("MiniCPM mac-media-probe")
print("  defaultOutputDeviceID : \(output.deviceID)")
print("  defaultOutputName     : \(output.name)")
print("  transportType         : 0x\(String(output.transportType, radix: 16))")
print("  classifiedRoute       : \(output.route.rawValue) (private=\(output.route.isPrivate))")
