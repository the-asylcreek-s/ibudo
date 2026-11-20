// swift-tools-version: 6.2
import PackageDescription
import Foundation

let localFramework = "BinaryTarget/GhosttyKit.xcframework"
let useLocalFramework = FileManager.default.fileExists(
    atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(localFramework).path
)

// Swift 6.2's upcoming features, on for every target so the package builds
// the same under a host that enables them.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("ExistentialAny"),
]
// Ibudo's local GhosttyKit carries ghostty_config_host_configuration (vendor patch 0023).
let hostConfigurationSettings: [SwiftSetting] = useLocalFramework ? [.define("GHOSTTY_HOST_CONFIGURATION")] : []

let package = Package(
    name: "GhosttyKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v15),
        .macOS(.v13),
        .macCatalyst(.v15),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "GhosttyKit", targets: ["GhosttyKit"]),
        .library(name: "GhosttyTerminal", targets: ["GhosttyTerminal"]),
        .library(name: "ShellCraftKit", targets: ["ShellCraftKit"]),
        .library(name: "GhosttyTheme", targets: ["GhosttyTheme"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Lakr233/DisplayLink.git", from: "3.0.1"),
    ],
    targets: [
        .target(
            name: "GhosttyKit",
            dependencies: ["libghostty"],
            path: "Sources/GhosttyKit",
            swiftSettings: swiftSettings,
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Carbon", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "GhosttyTerminal",
            dependencies: ["GhosttyKit", "DisplayLink"],
            path: "Sources/GhosttyTerminal",
            resources: [
                .copy("Resources/Ghostty"),
                .copy("Resources/terminfo"),
                .process("Resources/Localization"),
            ],
            swiftSettings: swiftSettings + hostConfigurationSettings
        ),
        .target(
            name: "ShellCraftKit",
            dependencies: ["GhosttyTerminal"],
            path: "Sources/ShellCraftKit",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "GhosttyTheme",
            dependencies: ["GhosttyTerminal"],
            path: "Sources/GhosttyTheme",
            exclude: ["LICENSE"],
            swiftSettings: swiftSettings
        ),
        useLocalFramework ? .binaryTarget(name: "libghostty", path: localFramework) : .binaryTarget(
            name: "libghostty",
            url: "https://github.com/Lakr233/libghostty-spm/releases/download/upstream.5ebe501a6342/GhosttyKit.xcframework.zip",
            checksum: "219749b57f4677c8a6bc6b18f3a9684a92fb7a35a0509dd32e6caff4b9e78450"
        ),
        .testTarget(
            name: "GhosttyKitTest",
            dependencies: ["GhosttyKit", "GhosttyTerminal", "GhosttyTheme", "ShellCraftKit"],
            swiftSettings: swiftSettings + hostConfigurationSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
