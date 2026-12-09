import XCTest

@testable import IbudoCore

final class SyntaxThemeEncoderSwiftPMTests: XCTestCase {
  private typealias Rule = ThemeDefinition.SyntaxRule

  private func encoded(_ theme: ThemeDefinition) throws -> [String: Any] {
    let json = try theme.textMateThemeJSON()
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
  }

  private func tokenColors(_ object: [String: Any]) throws -> [[String: Any]] {
    try XCTUnwrap(object["tokenColors"] as? [[String: Any]])
  }

  func testEncodesNameTypeAndEditorColours() throws {
    var theme = ThemeDefinition.gruvboxDark
    theme.name = "none"
    theme.syntax = [Rule(scopes: ["keyword"], foreground: ThemeColor(hex: "#fb4934")!)]
    let object = try encoded(theme)
    XCTAssertEqual(object["name"] as? String, "ibudo")
    XCTAssertEqual(object["type"] as? String, "dark")
    let colors = try XCTUnwrap(object["colors"] as? [String: String])
    XCTAssertEqual(colors["editor.foreground"], "#ebdbb2")
    XCTAssertEqual(colors["editor.background"], "#1d2021")
  }

  func testRulesKeepScopesSixDigitColoursAndFontStyle() throws {
    var theme = ThemeDefinition.gruvboxDark
    theme.syntax = [
      Rule(scopes: [], foreground: ThemeColor(hex: "#ebdbb2")),
      Rule(scopes: ["comment", "punctuation.definition.comment"], foreground: ThemeColor(hex: "#928374"), fontStyle: "italic"),
      // `""` clears an inherited style, which differs from no style at all.
      Rule(scopes: ["markup.bold"], foreground: nil, fontStyle: ""),
      // 50% white over #1d2021 is opaque in the output.
      Rule(scopes: ["string"], foreground: ThemeColor(hex: "#ffffff80")),
    ]
    let rules = try tokenColors(encoded(theme))
    XCTAssertEqual(rules.count, 4)
    XCTAssertNil(rules[0]["scope"], "A rule without scopes is the theme's global default")
    XCTAssertEqual((rules[0]["settings"] as? [String: String])?["foreground"], "#ebdbb2")
    XCTAssertEqual(rules[1]["scope"] as? [String], ["comment", "punctuation.definition.comment"])
    XCTAssertEqual(rules[1]["settings"] as? [String: String], ["foreground": "#928374", "fontStyle": "italic"])
    XCTAssertEqual(rules[2]["settings"] as? [String: String], ["fontStyle": ""])
    XCTAssertEqual((rules[3]["settings"] as? [String: String])?["foreground"], "#8e9090")
  }

  func testEmptySyntaxFallsBackToRulesFromThePalette() throws {
    let theme = ThemeDefinition.gruvboxDark
    XCTAssertTrue(theme.syntax.isEmpty)
    let rules = try tokenColors(encoded(theme))
    let expected = GhosttyThemeMapper.syntaxRules(
      foreground: theme.terminal.foreground ?? theme.chrome.foreground, palette: theme.terminal.palette)
    XCTAssertEqual(rules.count, expected.count)
    XCTAssertGreaterThan(rules.count, 1)
    let keyword = try XCTUnwrap(rules.first { ($0["scope"] as? [String])?.contains("keyword") == true })
    XCTAssertEqual((keyword["settings"] as? [String: String])?["foreground"], theme.terminal.palette[9]?.hex)
  }
}
