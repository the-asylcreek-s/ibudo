import AppKit
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class IbudoFontTokenTests: XCTestCase {
  private var original: ResolvedFonts!

  override func setUp() async throws {
    original = FontState.shared.fonts
  }

  override func tearDown() async throws {
    FontState.shared.apply(original)
  }

  private func apply(_ preferences: FontPreferences, ghostty: GhosttyFontDefaults? = nil) {
    FontState.shared.apply(FontResolver.resolve(preferences, ghostty: ghostty))
  }

  func testSystemUIFontScalesWithUISizeAndIsNotMapleMono() {
    apply(FontPreferences(uiSize: 15))

    let font = IbudoTheme.uiFont(size: 13)

    XCTAssertEqual(font.pointSize, 15, accuracy: 0.01)
    XCTAssertFalse(font.familyName?.contains("Maple") ?? false)
    XCTAssertFalse(font.isFixedPitch)
  }

  func testCodeFontUsesSystemMonoAndConfiguredWeight() {
    apply(FontPreferences(monoWeight: 700))

    let font = IbudoTheme.codeFont()

    XCTAssertEqual(font.fontName, NSFont.monospacedSystemFont(ofSize: 13, weight: .bold).fontName)
    XCTAssertNotEqual(
      font.fontName, NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName)
  }

  func testCodeFontSizeIsMonoSizePlusOffset() {
    apply(FontPreferences(monoSize: 15))

    XCTAssertEqual(IbudoTheme.codeFont(offset: -2).pointSize, 13, accuracy: 0.01)
  }

  func testGhosttyFamilyDrivesCodeFontWhenNothingIsSet() {
    apply(FontPreferences(), ghostty: GhosttyFontDefaults(families: [], size: 16))

    XCTAssertEqual(IbudoTheme.codeFont().pointSize, 16, accuracy: 0.01)
    XCTAssertTrue(IbudoTheme.codeFont().isFixedPitch)
  }
}
