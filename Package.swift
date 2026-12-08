// swift-tools-version: 6.0

import Foundation
import PackageDescription

// Match the framework selection in the vendored Ghostty package.
let hasPatchedGhosttyKit = FileManager.default.fileExists(
  atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("vendor/libghostty-spm/BinaryTarget/GhosttyKit.xcframework").path
)

let package = Package(
  name: "Ibudo",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .executable(name: "ibudo-keymap-schema", targets: ["IbudoKeymapSchemaTool"]),
    .library(
      name: "IbudoCore",
      targets: ["IbudoCore"]),
    .library(
      name: "IbudoDiagnostics",
      targets: ["IbudoDiagnostics"]),
    .library(
      name: "IbudoPaneRuntime",
      targets: ["IbudoPaneRuntime"]),
    .library(
      name: "IbudoStorage",
      targets: ["IbudoStorage"]),
    .library(
      name: "IbudoCommands",
      targets: ["IbudoCommands"]),
    .library(
      name: "IbudoTerminalRuntime",
      targets: ["IbudoTerminalRuntime"]),
    .library(
      name: "IbudoBrowserRuntime",
      targets: ["IbudoBrowserRuntime"]),
    .library(
      name: "IbudoServices",
      targets: ["IbudoServices"]),
    .library(
      name: "IbudoWebAssets",
      targets: ["IbudoWebAssets"]),
    .library(
      name: "IbudoDiffRuntime",
      targets: ["IbudoDiffRuntime"]),
  ],
  dependencies: [
    .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.0"),
    .package(path: "vendor/libghostty-spm"),
    .package(path: "vendor/oniguruma"),
  ],
  targets: [
    .executableTarget(
      name: "IbudoKeymapSchemaTool",
      dependencies: ["IbudoCommands", "IbudoCore"],
      path: "Tools/IbudoKeymapSchemaTool"),
    .target(
      name: "IbudoCore",
      path: "IbudoCore"),
    .target(
      name: "IbudoDiagnostics",
      dependencies: ["IbudoCore"],
      path: "IbudoDiagnostics"),
    .target(
      name: "IbudoPaneRuntime",
      dependencies: ["IbudoCore"],
      path: "IbudoPaneRuntime"),
    .target(
      name: "IbudoStorage",
      dependencies: [
        "IbudoCore",
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      path: "IbudoStorage"),
    .target(
      name: "IbudoCommands",
      dependencies: ["IbudoCore"],
      path: "IbudoCommands"),
    .target(
      name: "IbudoTerminalRuntime",
      dependencies: [
        "IbudoCore",
        "IbudoServices",
        .product(name: "GhosttyTerminal", package: "libghostty-spm"),
      ],
      path: "IbudoTerminalRuntime"),
    .target(
      name: "IbudoBrowserRuntime",
      dependencies: [
        "IbudoCore",
        "IbudoDiagnostics",
      ],
      path: "IbudoBrowserRuntime",
      linkerSettings: [
        .linkedFramework("AppKit"),
        .linkedFramework("WebKit"),
      ]),
    .target(
      name: "IbudoServices",
      dependencies: ["IbudoCore", "IbudoDiagnostics"],
      path: "IbudoServices",
      linkerSettings: [
        .linkedFramework("CoreServices"),
        .linkedFramework("Security"),
      ]),
    .target(
      name: "IbudoWebAssets",
      dependencies: ["IbudoCore"],
      path: "IbudoWebAssets",
      resources: [
        .copy("NativeSyntax")
      ]),
    .target(
      name: "IbudoDiffRuntime",
      dependencies: [
        "IbudoCore", "IbudoDiagnostics", "IbudoWebAssets",
        .product(name: "NativeOniguruma", package: "oniguruma"),
      ],
      path: "IbudoDiffRuntime",
      linkerSettings: [
        .linkedFramework("AppKit"),
        .linkedFramework("JavaScriptCore"),
      ]),
    .testTarget(
      name: "IbudoCoreSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoWebAssets"],
      path: "SwiftPMTests/IbudoCoreSwiftPMTests"),
    .testTarget(
      name: "IbudoDiagnosticsSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoDiagnostics"],
      path: "SwiftPMTests/IbudoDiagnosticsSwiftPMTests"),
    .testTarget(
      name: "IbudoPaneRuntimeSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoPaneRuntime"],
      path: "SwiftPMTests/IbudoPaneRuntimeSwiftPMTests"),
    .testTarget(
      name: "IbudoStorageSwiftPMTests",
      dependencies: [
        "IbudoCore",
        "IbudoStorage",
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      path: "SwiftPMTests/IbudoStorageSwiftPMTests"),
    .testTarget(
      name: "IbudoConfigurationSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoStorage"],
      path: "SwiftPMTests/IbudoConfigurationSwiftPMTests"),
    .testTarget(
      name: "IbudoCommandsSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoStorage", "IbudoCommands"],
      path: "SwiftPMTests/IbudoCommandsSwiftPMTests"),
    .testTarget(
      name: "IbudoTerminalRuntimeSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoTerminalRuntime", "IbudoServices"],
      path: "SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests",
      swiftSettings: hasPatchedGhosttyKit ? [.define("GHOSTTY_HOST_CONFIGURATION")] : []),
    .testTarget(
      name: "IbudoBrowserRuntimeSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoDiagnostics", "IbudoBrowserRuntime"],
      path: "SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests"),
    .testTarget(
      name: "IbudoServicesSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoDiagnostics", "IbudoServices"],
      path: "SwiftPMTests/IbudoServicesSwiftPMTests"),
    .testTarget(
      name: "IbudoDiffRuntimeSwiftPMTests",
      dependencies: ["IbudoDiffRuntime", "IbudoWebAssets"],
      path: "SwiftPMTests/IbudoDiffRuntimeSwiftPMTests"),
  ]
)
