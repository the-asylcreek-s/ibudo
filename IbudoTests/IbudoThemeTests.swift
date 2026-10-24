import AppKit
@testable import IbudoAppShell
import XCTest

@MainActor
final class IbudoThemeTests: XCTestCase {
  func testGruvboxThemeTokensMatchAcceptedBaseline() {
    XCTAssertEqual(IbudoTheme.name, "Gruvbox")
    XCTAssertEqual(IbudoTheme.accentHex, "#458588")
    XCTAssertEqual(IbudoTheme.backgroundHex, "#1d2021")
    XCTAssertEqual(IbudoTheme.foregroundHex, "#ebdbb2")
    XCTAssertEqual(IbudoTheme.selectionBackgroundHex, "#ebdbb2")
    XCTAssertEqual(IbudoTheme.selectionForegroundHex, "#1d2021")
    XCTAssertEqual(IbudoTheme.cursorColorHex, "#ebdbb2")
    XCTAssertEqual(IbudoTheme.cursorTextHex, "#1d2021")
    XCTAssertEqual(IbudoTheme.paletteHexByIndex.count, 16)
    XCTAssertEqual(
      IbudoTheme.paletteHexByIndex,
      [
        "#1d2021",
        "#cc241d",
        "#98971a",
        "#d79921",
        "#458588",
        "#b16286",
        "#689d6a",
        "#a89984",
        "#928374",
        "#fb4934",
        "#b8bb26",
        "#fabd2f",
        "#83a598",
        "#d3869b",
        "#8ec07c",
        "#ebdbb2",
      ])
    XCTAssertEqual(IbudoTheme.selectedTextHex, "#fabd2f")
    XCTAssertEqual(IbudoTheme.uiFontName, "Maple Mono")
    XCTAssertEqual(IbudoTheme.codeFontName, "Maple Mono")
    XCTAssertTrue(IbudoTheme.translucentSidebarEnabled)
    XCTAssertEqual(IbudoTheme.contrastReference, 60)
    XCTAssertEqual(IbudoTheme.backgroundOpacity, 0.5)
    XCTAssertEqual(IbudoTheme.backgroundGlass, .regular)
    XCTAssertEqual(IbudoTheme.nsBackgroundSurface.alphaComponent, 0.5, accuracy: 0.0001)
  }

  func testFontFallbackKeepsAppLaunchableWithoutMapleMono() {
    XCTAssertNotNil(IbudoTheme.uiFont(size: 14))
    XCTAssertNotNil(IbudoTheme.codeFont(size: 14))
  }
}
