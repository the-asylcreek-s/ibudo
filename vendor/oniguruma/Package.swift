// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "NativeOniguruma",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "NativeOniguruma", targets: ["NativeOniguruma"])
  ],
  targets: [
    .target(
      name: "NativeOniguruma",
      path: "Sources/NativeOniguruma",
      // Data tables are #included by unicode.c, not compiled on their own.
      exclude: [
        "onig/unicode_egcb_data.c",
        "onig/unicode_fold_data.c",
        "onig/unicode_property_data.c",
        "onig/unicode_property_data_posix.c",
        "onig/unicode_wb_data.c",
      ],
      cSettings: [
        .headerSearchPath("onig"),
        .unsafeFlags(["-w"]),
      ],
      linkerSettings: [.linkedFramework("JavaScriptCore")])
  ]
)
