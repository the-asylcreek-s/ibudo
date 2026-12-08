import Foundation
import IbudoCore
import Testing

/// Gruvbox Dark Hard as shipped in Ghostty's built-in themes.
private let gruvboxDarkHard = """
  palette = 0=#1d2021
  palette = 1=#cc241d
  palette = 2=#98971a
  palette = 3=#d79921
  palette = 4=#458588
  palette = 5=#b16286
  palette = 6=#689d6a
  palette = 7=#a89984
  palette = 8=#928374
  palette = 9=#fb4934
  palette = 10=#b8bb26
  palette = 11=#fabd2f
  palette = 12=#83a598
  palette = 13=#d3869b
  palette = 14=#8ec07c
  palette = 15=#ebdbb2
  background = #1d2021
  foreground = #ebdbb2
  cursor-color = #ebdbb2
  cursor-text = #1d2021
  selection-background = #665c54
  selection-foreground = #ebdbb2
  """

@Suite("GhosttyTheme")
struct GhosttyThemeSwiftPMTests {
  @Test
  func parsesEveryColorKey() {
    let file = GhosttyThemeParser.parse(gruvboxDarkHard)
    #expect(file.palette.count == 16)
    #expect(file.palette[4]?.hex == "#458588")
    #expect(file.background?.hex == "#1d2021")
    #expect(file.foreground?.hex == "#ebdbb2")
    #expect(file.cursorColor?.hex == "#ebdbb2")
    #expect(file.cursorText?.hex == "#1d2021")
    #expect(file.selectionBackground?.hex == "#665c54")
    #expect(file.selectionForeground?.hex == "#ebdbb2")
  }

  @Test
  func ignoresCommentsBlankLinesUnknownKeysAndNonHexValues() {
    let file = GhosttyThemeParser.parse(
      """
      # a comment

      font-size = 14
      palette = 1=#ff0000
      palette = 16=#00ff00
      palette = x=#00ff00
      cursor-color = cell-foreground
      cursor-text = cell-background
      background = "#101010"
      foreground = eeeeee
      selection-background = red
      """)
    #expect(file.palette == [1: ThemeColor(hex: "#ff0000")!])
    #expect(file.cursorColor == nil)
    #expect(file.cursorText == nil)
    #expect(file.background?.hex == "#101010")
    #expect(file.foreground?.hex == "#eeeeee")
    #expect(file.selectionBackground == nil)
  }

  @Test
  func mapsGruvboxDarkHard() throws {
    let theme = try GhosttyThemeMapper.definition(
      id: "ghostty:Gruvbox Dark Hard", name: "Gruvbox Dark Hard",
      from: GhosttyThemeParser.parse(gruvboxDarkHard))
    #expect(theme.id == "ghostty:Gruvbox Dark Hard")
    #expect(theme.appearance == .dark)
    #expect(theme.chrome.background.hex == "#1d2021")
    #expect(theme.chrome.foreground.hex == "#ebdbb2")
    #expect(theme.chrome.accent == theme.terminal.palette[4])
    #expect(theme.chrome.selectedText == theme.terminal.palette[11])
    #expect(theme.chrome.error == theme.terminal.palette[1])
    #expect(theme.chrome.warning == theme.terminal.palette[3])
    #expect(theme.chrome.success == theme.terminal.palette[2])
    #expect(theme.terminal.palette.count == 16)
    #expect(theme.terminal.selectionBackground?.hex == "#665c54")

    // Default foreground first, then the palette-derived rules.
    #expect(theme.syntax.first == .init(scopes: [], foreground: theme.chrome.foreground))
    let comment = try #require(theme.syntax.first { $0.scopes.contains("comment") })
    #expect(comment.foreground == theme.terminal.palette[8])
    #expect(comment.fontStyle == "italic")
    let string = try #require(theme.syntax.first { $0.scopes.contains("string") })
    #expect(string.foreground == theme.terminal.palette[10])
    let keyword = try #require(theme.syntax.first { $0.scopes.contains("keyword") })
    #expect(keyword.foreground == theme.terminal.palette[9])
  }

  @Test
  func lightBackgroundIsLightAppearance() throws {
    var file = GhosttyThemeFile()
    file.background = ThemeColor(hex: "#f9f5d7")
    file.foreground = ThemeColor(hex: "#3c3836")
    #expect(try GhosttyThemeMapper.definition(id: "x", name: "x", from: file).appearance == .light)
  }

  @Test
  func missingBackgroundOrForegroundThrows() {
    var file = GhosttyThemeFile()
    #expect(throws: ThemeError.missingRequiredColor("background")) {
      try GhosttyThemeMapper.definition(id: "x", name: "x", from: file)
    }
    file.background = ThemeColor(hex: "#000000")
    #expect(throws: ThemeError.missingRequiredColor("foreground")) {
      try GhosttyThemeMapper.definition(id: "x", name: "x", from: file)
    }
  }

  @Test
  func syntaxRulesFallBackToNormalColorWhenBrightIsMissing() {
    let red = ThemeColor(hex: "#cc0000")!
    let rules = GhosttyThemeMapper.syntaxRules(
      foreground: ThemeColor(hex: "#ffffff")!, palette: [1: red])
    #expect(rules.contains { $0.scopes.contains("keyword") && $0.foreground == red })
    #expect(!rules.contains { $0.scopes.contains("string") })
  }
}
