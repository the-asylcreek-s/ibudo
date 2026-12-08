import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct TerminalConfigThemeSwiftPMTests {
  private func color(_ hex: String) -> ThemeColor { ThemeColor(hex: hex)! }

  private func render(_ overrides: [TerminalConfigOverride]) -> [String] {
    let rendered = TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: nil, shouldReadImportedGhosttyConfig: false,
        appearanceOverrides: overrides, paneOverrides: [.custom("cursor-style", "bar")]))
    let lines = rendered.postRecursiveContents.split(separator: "\n").map(String.init)
    guard let start = lines.firstIndex(of: "# ibudo_appearance") else { return [] }
    return Array(lines[(start + 1)...].prefix { !$0.hasPrefix("# ") })
  }

  @Test func rendersEveryColourAsAHexLine() {
    let terminal = ThemeDefinition.Terminal(
      background: color("#1d2021"), foreground: color("#ebdbb2"), cursor: color("#fe8019"),
      cursorText: color("#1d2021"), selectionBackground: color("#665c54"),
      selectionForeground: color("#fbf1c7"), palette: [0: color("#1d2021"), 15: color("#ebdbb2")])
    #expect(
      render(TerminalConfigOverride.themeOverrides(terminal)) == [
        "background = #1d2021", "foreground = #ebdbb2", "cursor-color = #fe8019",
        "cursor-text = #1d2021", "selection-background = #665c54",
        "selection-foreground = #fbf1c7", "palette = 0=#1d2021", "palette = 15=#ebdbb2",
      ])
  }

  @Test func missingKeysEmitNothing() {
    #expect(TerminalConfigOverride.themeOverrides(ThemeDefinition.Terminal()).isEmpty)
    #expect(
      TerminalConfigOverride.themeOverrides(
        ThemeDefinition.Terminal(palette: [9: color("#ff1744")])) == [.palette(9, "#ff1744")])
  }

  @Test func alphaIsCompositedOverTheThemeBackground() {
    let terminal = ThemeDefinition.Terminal(
      background: color("#000000"), selectionBackground: color("#ffffff80"))
    #expect(
      render(TerminalConfigOverride.themeOverrides(terminal)) == [
        "background = #000000", "selection-background = #808080",
      ])
  }

  @Test func colourLinesFollowFontLinesInTheSameSection() {
    let overrides: [TerminalConfigOverride] = [.fontSize(14), .background("#101010")]
    #expect(render(overrides) == ["font-size = 14", "background = #101010"])
  }

  @Test func fingerprintChangesWithTheTheme() {
    func fingerprint(_ hex: String) -> String {
      TerminalConfigSandwichRenderer().render(
        TerminalConfigSandwichRequest(
          importedGhosttyConfigPath: nil, shouldReadImportedGhosttyConfig: false,
          appearanceOverrides: [.background(hex)])
      ).fingerprint
    }
    #expect(fingerprint("#101010") != fingerprint("#202020"))
  }
}
