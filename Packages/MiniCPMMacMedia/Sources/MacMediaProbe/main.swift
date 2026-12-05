import Darwin
import Foundation
import MiniCPMDuplexCore
import MiniCPMMacMedia

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--help"] || arguments == ["-h"] {
    print("""
        Usage: mac-media-probe [--probe-aec | --watch-route <seconds>]

        Examples:
          mac-media-probe
          mac-media-probe --probe-aec
          mac-media-probe --watch-route 10
        """)
    exit(0)
}

let watchSeconds: Double?
if arguments.isEmpty || arguments == ["--probe-aec"] {
    watchSeconds = nil
} else if arguments.count == 2, arguments[0] == "--watch-route",
          let seconds = Double(arguments[1]), seconds > 0, seconds <= 3600 {
    watchSeconds = seconds
} else {
    fail("Expected --probe-aec or --watch-route with seconds in (0, 3600]. Try mac-media-probe --watch-route 10 or see --help.", code: 2)
}

/// Standalone hardware probe CLI (`swift run --package-path Packages/MiniCPMMacMedia mac-media-probe`)
/// allowing rapid macOS CoreAudio / VoiceProcessingIO inspection without opening Xcode.
let output = CoreAudioRouteInspector.currentDefaultOutput()
print("MiniCPM mac-media-probe")
print("  defaultOutputDeviceID : \(output.deviceID)")
print("  defaultOutputName     : \(output.name)")
print("  transportType         : 0x\(String(output.transportType, radix: 16))")
print("  classifiedRoute       : \(output.route.rawValue) (private=\(output.route.isPrivate))")

if arguments == ["--probe-aec"] {
    do {
        if try AudioEngineGraph.probeAEC() {
            print("  VoiceProcessingIO AEC: enabled; AVAudioEngine started")
        } else {
            fail("VoiceProcessingIO AEC unavailable; AVAudioEngine started without it.")
        }
    } catch {
        fail("VoiceProcessingIO AEC setup failed: \(error.localizedDescription)")
    }
}

if let watchSeconds {
    let observer = CoreAudioRouteObserver { snapshot in
        print("  routeChanged          : \(snapshot.deviceID) \(snapshot.name) [\(snapshot.route.rawValue)]")
    }
    let status = observer.startObserving()
    guard status == 0 else { fail("Couldn't observe the default output (CoreAudio \(status)).") }
    print("  watchingRouteSeconds  : \(watchSeconds)")
    try await Task.sleep(for: .seconds(watchSeconds))
    observer.stop()
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("mac-media-probe: \(message)\n".utf8))
    exit(code)
}
