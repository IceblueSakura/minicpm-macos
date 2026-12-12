// swift-tools-version: 6.3
import PackageDescription

// Pure SwiftUI desktop views for MiniCPM macOS: Companion HUD, Live Workspace, Dual-track Replay,
// 4-layer Inspector, Theme Picker, and Markdown renderer. Depends only on MiniCPMDesign + MiniCPMDuplexCore.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "MiniCPMDuplexUI",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS("27.0")],
    products: [.library(name: "MiniCPMDuplexUI", targets: ["MiniCPMDuplexUI"])],
    dependencies: [
        .package(path: "../MiniCPMDesign"),
        .package(path: "../MiniCPMDuplexCore"),
    ],
    targets: [
        .target(
            name: "MiniCPMDuplexUI",
            dependencies: [
                .product(name: "MiniCPMDesign", package: "MiniCPMDesign"),
                .product(name: "MiniCPMDuplexCore", package: "MiniCPMDuplexCore"),
            ],
            resources: [.process("Resources")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MiniCPMDuplexUITests",
            dependencies: [
                "MiniCPMDuplexUI",
                .product(name: "MiniCPMDesign", package: "MiniCPMDesign"),
                .product(name: "MiniCPMDuplexCore", package: "MiniCPMDuplexCore"),
            ],
            swiftSettings: swiftSettings
        ),
    ]
)
