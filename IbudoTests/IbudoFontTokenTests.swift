import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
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

  func testScaledMetricIsUnchangedAtTheDefaultSizeAndFollowsTheInterfaceSize() {
    apply(FontPreferences())
    XCTAssertEqual(IbudoTheme.scaled(28), 28)
    XCTAssertEqual(IbudoTheme.scaledExtra(28), 0)

    apply(FontPreferences(uiSize: 20))
    XCTAssertEqual(IbudoTheme.scaled(28), 43, accuracy: 0.01)  // 43.07, to half points
    XCTAssertEqual(IbudoTheme.scaledExtra(28), 15, accuracy: 0.01)

    apply(FontPreferences(uiSize: 12))
    XCTAssertEqual(IbudoTheme.scaled(28), 26, accuracy: 0.01)  // 25.85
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

  func testLiveBonsplitSurfaceFollowsInterfaceFont() {
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: WorkspaceTabLayoutState.initial(
        slotID: "slot-1", paneContentID: "pane-1", now: Date(timeIntervalSince1970: 1)),
      paneContents: [
        PaneContentRecord(
          id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1")
      ],
      applySnapshot: { _ in .applied("tab-1") })
    let appearance = { surface.controller.configuration.appearance }
    XCTAssertNil(appearance().tabTitleFontName)

    apply(FontPreferences(uiFamily: "Menlo", uiStyle: "Italic", uiSize: 20))

    XCTAssertEqual(appearance().tabTitleFontName, "Menlo")
    XCTAssertEqual(appearance().tabTitleFontStyle, "Italic")
    XCTAssertEqual(appearance().tabTitleFontSize, 11 * 20 / 13, accuracy: 0.01)
    XCTAssertEqual(appearance().iconScale, 20 / 13, accuracy: 0.01)

    apply(FontPreferences())

    XCTAssertNil(appearance().tabTitleFontName)
    XCTAssertEqual(appearance().tabTitleFontSize, 11, accuracy: 0.01)
    XCTAssertEqual(appearance().iconScale, 1, accuracy: 0.01)
  }

  func testNativeFieldsRereadTheirTokenFontOnFontChange() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let container = NSView()
    let field = ThemeTextField(labelWithString: "")
    field.tokenFont = { IbudoTheme.uiFont(size: 11) }
    container.addSubview(field)
    window.contentView = container
    defer { window.close() }
    XCTAssertEqual(field.font?.pointSize ?? 0, 11, accuracy: 0.01)

    apply(FontPreferences(uiSize: 20))

    XCTAssertEqual(field.font?.pointSize ?? 0, 11 * 20 / 13, accuracy: 0.01)
  }
}
