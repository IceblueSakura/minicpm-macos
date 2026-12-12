// swift-tools-version: 6.3
import PackageDescription

// macOS-only hardware media layer: AVAudioEngine + VoiceProcessingIO AEC, CoreAudio route monitoring (L3),
// authoritative hardware capture truth (L1), dual-track call recording (I9) with temporary physical bypass (I5),
// and future ScreenCaptureKit / camera pipelines. Zero UI or inference-engine dependencies.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "MiniCPMMacMedia",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "MiniCPMMacMedia", targets: ["MiniCPMMacMedia"]),
        .executable(name: "mac-media-probe", targets: ["MacMediaProbe"]),
    ],
    dependencies: [
        .package(path: "../MiniCPMDuplexCore"),
    ],
    targets: [
        .target(name: "DefaultOutputListener", linkerSettings: [.linkedFramework("CoreAudio")]),
        .target(
            name: "MiniCPMMacMedia",
            dependencies: ["DefaultOutputListener", .product(name: "MiniCPMDuplexCore", package: "MiniCPMDuplexCore")],
            resources: [.process("Resources")],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "MacMediaProbe",
            dependencies: ["MiniCPMMacMedia", .product(name: "MiniCPMDuplexCore", package: "MiniCPMDuplexCore")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MiniCPMMacMediaTests",
            dependencies: ["MiniCPMMacMedia", .product(name: "MiniCPMDuplexCore", package: "MiniCPMDuplexCore")],
            swiftSettings: swiftSettings
        ),
    ]
)
