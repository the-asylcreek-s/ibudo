import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension GhosttyTerminalRuntimeSPMTests {
  private func resolvedColors(_ contents: String) throws -> ResolvedTerminalColors {
    try #require(
      GhosttyTerminalRuntimeAdapter.resolveColors(
        for: EffectiveTerminalConfiguration(
          contents: contents, fingerprint: "colors", layerNames: ["ibudo_toml"])))
  }

  @Test func testGhosttyConfigWithOnlyFontsMatchesTheBuiltInColours() throws {
    let defaults = try #require(GhosttyTerminalRuntimeAdapter.defaultColors)
    #expect(try resolvedColors("font-size = 15\n") == defaults)
  }

  @Test func testGhosttyConfigWithABackgroundDiffersFromTheBuiltInColours() throws {
    let defaults = try #require(GhosttyTerminalRuntimeAdapter.defaultColors)
    let colors = try resolvedColors("background = #123456\n")
    #expect(colors != defaults)
    #expect(colors.background == ThemeColor(hex: "#123456"))
  }

  @Test func testPostRecursiveThemeOverridesTheImportedGhosttyFile() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ghostty-colors-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let imported = directory.appendingPathComponent("config")
    try "background = #111111\nforeground = #eeeeee\n".write(
      to: imported, atomically: true, encoding: .utf8)

    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: imported.path, shouldReadImportedGhosttyConfig: true,
        appearanceOverrides: [.background("#222222"), .palette(1, "#aa0000")]))
    let colors = try #require(GhosttyTerminalRuntimeAdapter.resolveColors(for: rendered))

    #expect(colors.background == ThemeColor(hex: "#222222"))
    #expect(colors.foreground == ThemeColor(hex: "#eeeeee"))
    #expect(colors.palette[1] == ThemeColor(hex: "#aa0000"))
  }
}
