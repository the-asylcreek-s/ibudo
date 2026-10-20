// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "Ibudo",
  platforms: [
    .macOS(.v14)
  ],
  products: [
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
  ],
  targets: [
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
      exclude: [
        "DiffRenderer/web/.gitignore",
        "DiffRenderer/web/.npmrc",
        "DiffRenderer/web/.prettierignore",
        "DiffRenderer/web/.prettierrc",
        "DiffRenderer/web/.svelte-kit",
        "DiffRenderer/web/README.md",
        "DiffRenderer/web/eslint.config.js",
        "DiffRenderer/web/node_modules",
        "DiffRenderer/web/package.json",
        "DiffRenderer/web/pnpm-lock.yaml",
        "DiffRenderer/web/pnpm-workspace.yaml",
        "DiffRenderer/web/scripts",
        "DiffRenderer/web/src",
        "DiffRenderer/web/static",
        "DiffRenderer/web/tsconfig.json",
        "DiffRenderer/web/vite.config.ts",
        "DiffRenderer/web/vitest.config.ts",
        "DiffRenderer/web/vitest.setup.ts"
      ],
      resources: [
        .copy("DiffRenderer/web/build"),
        .copy("NativeSyntax")
      ]),
    .target(
      name: "IbudoDiffRuntime",
      dependencies: ["IbudoCore", "IbudoDiagnostics", "IbudoWebAssets"],
      path: "IbudoDiffRuntime",
      linkerSettings: [
        .linkedFramework("AppKit"),
        .linkedFramework("WebKit"),
        .linkedFramework("JavaScriptCore"),
      ]),
    .testTarget(
      name: "IbudoCoreSwiftPMTests",
      dependencies: ["IbudoCore"],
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
      dependencies: ["IbudoCore", "IbudoTerminalRuntime"],
      path: "SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests"),
    .testTarget(
      name: "IbudoBrowserRuntimeSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoDiagnostics", "IbudoBrowserRuntime"],
      path: "SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests"),
    .testTarget(
      name: "IbudoServicesSwiftPMTests",
      dependencies: ["IbudoCore", "IbudoDiagnostics", "IbudoServices"],
      path: "SwiftPMTests/IbudoServicesSwiftPMTests"),
    .testTarget(
      name: "IbudoWebAssetsSwiftPMTests",
      dependencies: ["IbudoWebAssets"],
      path: "SwiftPMTests/IbudoWebAssetsSwiftPMTests"),
    .testTarget(
      name: "IbudoDiffRuntimeSwiftPMTests",
      dependencies: ["IbudoDiffRuntime", "IbudoWebAssets"],
      path: "SwiftPMTests/IbudoDiffRuntimeSwiftPMTests"),
  ]
)
