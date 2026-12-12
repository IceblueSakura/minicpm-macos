// swift-tools-version: 6.3
import PackageDescription

// Engine-agnostic, UI-free rules and state machines for MiniCPM macOS:
// I1-I10 & L1-L5 invariants, capability intersection gating, abstract AssistantRuntime & MediaHost contracts,
// and deterministic fakes tested with `swift test`.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "MiniCPMDuplexCore",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS("27.0")],
    products: [.library(name: "MiniCPMDuplexCore", targets: ["MiniCPMDuplexCore"])],
    targets: [
        .target(
            name: "MiniCPMDuplexCore",
            resources: [.process("Resources")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MiniCPMDuplexCoreTests",
            dependencies: ["MiniCPMDuplexCore"],
            swiftSettings: swiftSettings
        ),
    ]
)
