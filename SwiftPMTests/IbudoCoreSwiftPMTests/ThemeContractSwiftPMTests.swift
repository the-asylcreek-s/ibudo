import Foundation
import IbudoCore
import Testing

@Suite("ThemeContract")
struct ThemeContractSwiftPMTests {
  @Test
  func parsesEveryHexForm() {
    #expect(ThemeColor(hex: "#abc") == ThemeColor(red: 0xaa, green: 0xbb, blue: 0xcc))
    #expect(ThemeColor(hex: "#abcd") == ThemeColor(red: 0xaa, green: 0xbb, blue: 0xcc, alpha: 0xdd))
    #expect(ThemeColor(hex: "#1d2021") == ThemeColor(red: 0x1d, green: 0x20, blue: 0x21))
    #expect(
      ThemeColor(hex: "#1d202180") == ThemeColor(red: 0x1d, green: 0x20, blue: 0x21, alpha: 0x80))
    #expect(ThemeColor(hex: "1d2021") == ThemeColor(hex: "#1D2021"))
    #expect(ThemeColor(hex: "#FfAa00") == ThemeColor(red: 255, green: 0xaa, blue: 0))
  }

  @Test
  func rejectsMalformedHex() {
    for value in ["", "#", "#12", "#GGGGGG", "#1234567", "#12345", "##123456", "#12 456"] {
      #expect(ThemeColor(hex: value) == nil, "\(value)")
    }
  }

  @Test
  func hexOmitsAlphaWhenOpaque() {
    #expect(ThemeColor(red: 0x1d, green: 0x20, blue: 0x21).hex == "#1d2021")
    #expect(ThemeColor(red: 0x1d, green: 0x20, blue: 0x21, alpha: 0x1a).hex == "#1d20211a")
  }

  @Test
  func gruvboxDarkRoundTripsThroughJSON() throws {
    let theme = ThemeDefinition.gruvboxDark
    let data = try JSONEncoder().encode(theme)
    #expect(try JSONDecoder().decode(ThemeDefinition.self, from: data) == theme)
  }

  @Test
  func paletteEncodesAsObjectKeyedByIndex() throws {
    let data = try JSONEncoder().encode(ThemeDefinition.gruvboxDark)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let terminal = try #require(json["terminal"] as? [String: Any])
    let palette = try #require(terminal["palette"] as? [String: String])
    #expect(palette["4"] == "#458588")
    #expect(palette.count == 16)
  }

  @Test
  func partialDefinitionWithSyntaxRulesRoundTrips() throws {
    let theme = ThemeDefinition(
      id: "partial", name: "Partial", appearance: .light,
      chrome: .init(
        background: ThemeColor(hex: "#fff")!, foreground: ThemeColor(hex: "#000")!,
        accent: ThemeColor(hex: "#00f")!, selectedText: ThemeColor(hex: "#f0f")!,
        error: ThemeColor(hex: "#f00")!, warning: ThemeColor(hex: "#f80")!,
        success: ThemeColor(hex: "#0f0")!),
      terminal: .init(cursor: ThemeColor(hex: "#12345678")!, palette: [3: ThemeColor(hex: "#abc")!]),
      syntax: [
        .init(scopes: ["comment", "string.quoted"], foreground: ThemeColor(hex: "#888")!),
        .init(scopes: ["keyword"], fontStyle: "bold italic"),
      ])
    let data = try JSONEncoder().encode(theme)
    let decoded = try JSONDecoder().decode(ThemeDefinition.self, from: data)
    #expect(decoded == theme)
    #expect(decoded.terminal.background == nil)
    #expect(decoded.terminal.palette.count == 1)
  }

  @Test
  func invalidColourStringThrows() {
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(ThemeColor.self, from: Data("\"#nothex\"".utf8))
    }
  }

  /// `"01"` would otherwise collide with `"1"` and trap in `Dictionary(uniqueKeysWithValues:)`.
  @Test(arguments: [["16": "#000000"], ["1": "#ffffff", "01": "#000000"]])
  func invalidPaletteIndexThrows(palette: [String: String]) throws {
    let data = try JSONEncoder().encode(ThemeDefinition.gruvboxDark)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var terminal = try #require(json["terminal"] as? [String: Any])
    terminal["palette"] = palette
    json["terminal"] = terminal
    let bad = try JSONSerialization.data(withJSONObject: json)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(ThemeDefinition.self, from: bad) }
  }

  @Test
  func gruvboxDarkMatchesShippedColours() {
    let chrome = ThemeDefinition.gruvboxDark.chrome
    #expect(chrome.background.hex == "#1d2021")
    #expect(chrome.foreground.hex == "#ebdbb2")
    #expect(chrome.accent.hex == "#458588")
    #expect(chrome.selectedText.hex == "#fabd2f")
    #expect(chrome.error.hex == "#fb4934")
    #expect(chrome.warning.hex == "#fe8019")
    #expect(chrome.success.hex == "#b8bb26")
    #expect(ThemeDefinition.gruvboxDark.terminal.palette.count == 16)
    #expect(ThemeDefinition.gruvboxDark.appearance == .dark)
  }
}
