// swift-tools-version: 6.3
import PackageDescription

// macOS-only design foundation for Sidelamp (MiniCPMDesign): 3 surfaces × 4 model accents, Colors.xcassets
// (one-way synced from minicpm-design), BrandMark, SidelampMenuBarIcon, DualTrackWaveformView, typography helpers,
// and core L10n. Zero business logic or engine dependencies.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "MiniCPMDesign",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS("27.0")],
    products: [.library(name: "MiniCPMDesign", targets: ["MiniCPMDesign"])],
    targets: [
        .target(
            name: "MiniCPMDesign",
            resources: [.process("Resources")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MiniCPMDesignTests",
            dependencies: ["MiniCPMDesign"],
            swiftSettings: swiftSettings
        ),
    ]
)
