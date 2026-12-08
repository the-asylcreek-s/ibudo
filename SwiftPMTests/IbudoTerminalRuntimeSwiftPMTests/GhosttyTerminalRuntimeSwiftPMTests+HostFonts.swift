import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension GhosttyTerminalRuntimeSPMTests {
  @Test func testHostConfigurationDecodesFontKeysWhenPresentAndNilWhenAbsent() throws {
    let base = #"""
      "command":null,"environment":{},"cursorColor":null,"cursorText":null,
      "scrollbackLimit":1,"scrollbackLimitLines":null
      """#
    let withFonts = try JSONDecoder().decode(
      TerminalResolvedHostConfiguration.self,
      from: Data(#"{\#(base),"fontFamily":["Maple Mono"],"fontSize":15.5}"#.utf8))
    #expect(withFonts.fontFamily == ["Maple Mono"])
    #expect(withFonts.fontSize == 15.5)

    let withoutFonts = try JSONDecoder().decode(
      TerminalResolvedHostConfiguration.self, from: Data("{\(base)}".utf8))
    #expect(withoutFonts.fontFamily == nil)
    #expect(withoutFonts.fontSize == nil)
  }

  #if GHOSTTY_HOST_CONFIGURATION
  private func resolvedFonts(_ contents: String) throws -> TerminalResolvedHostConfiguration {
    try #require(
      GhosttyTerminalRuntimeAdapter.resolveHostConfiguration(
        for: EffectiveTerminalConfiguration(
          contents: contents, fingerprint: "host-fonts", layerNames: ["ibudo_toml"])))
  }

  @Test func testResolvedHostConfigurationReadsConfiguredFontFamilyAndSize() throws {
    let resolved = try resolvedFonts("font-family = \"Maple Mono\"\nfont-size = 15\n")
    #expect(resolved.fontFamily == ["Maple Mono"])
    #expect(resolved.fontSize == 15)
  }

  @Test func testResolvedHostConfigurationReportsUnsetFontFamilyAndDefaultSize() throws {
    let resolved = try resolvedFonts("scrollback-limit = 1000\n")
    #expect(resolved.fontFamily == [])
    #expect(resolved.fontSize == 13)
  }

  @Test func testResolvedHostConfigurationFontFamilyResetKeepsOnlyLaterEntries() throws {
    let resolved = try resolvedFonts("font-family = \"A\"\nfont-family = \"\"\nfont-family = \"B\"\n")
    #expect(resolved.fontFamily == ["B"])
  }
  #endif
}
