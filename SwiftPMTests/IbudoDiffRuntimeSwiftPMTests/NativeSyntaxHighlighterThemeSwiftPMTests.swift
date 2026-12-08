import IbudoCore
import XCTest

@testable import IbudoDiffRuntime

final class NativeSyntaxHighlighterThemeSwiftPMTests: XCTestCase {
  private func theme(coloring hex: String) -> ThemeDefinition {
    var theme = ThemeDefinition.gruvboxDark
    theme.syntax = [.init(scopes: ["source"], foreground: ThemeColor(hex: hex))]
    return theme
  }

  func testSetThemeRecolorsTheSameSource() async throws {
    let highlighter = NativeSyntaxHighlighter()
    let source = "let value = 42"
    let bundled = try await highlighter.highlight(source, language: "swift")
    XCTAssertGreaterThan(Set(bundled.map(\.color)).count, 1, "The default is the bundled Gruvbox")

    highlighter.setTheme(theme(coloring: "#ff0000"))
    let red = try await highlighter.highlight(source, language: "swift")
    XCTAssertEqual(Set(red.map { $0.color.lowercased() }), ["#ff0000"])

    // Same source and language: a stale cached result would keep the old colour.
    highlighter.setTheme(theme(coloring: "#00ff00"))
    let green = try await highlighter.highlight(source, language: "swift")
    XCTAssertEqual(Set(green.map { $0.color.lowercased() }), ["#00ff00"])
    XCTAssertEqual(green.map(\.offset), red.map(\.offset))
  }
}
