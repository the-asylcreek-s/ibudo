import AppKit
@testable import IbudoAppShell
import SwiftUI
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

  func testPaneHeadersAndNativeControlsUseUIFont() {
    XCTAssertEqual(
      BonsplitWorkspaceTabSurface.configuration.appearance.tabTitleFontName,
      IbudoTheme.uiFontName
    )

    let summaryRow = ComposerSourceCommentSummaryNSView(frame: .zero)
    XCTAssertEqual(summaryRow.pathField.font?.fontName, IbudoTheme.uiFont(size: 11, weight: .medium).fontName)
    XCTAssertEqual(summaryRow.rangeField.font?.fontName, IbudoTheme.uiFont(size: 11, weight: .medium).fontName)
    XCTAssertEqual(summaryRow.commentField.font?.fontName, IbudoTheme.uiFont(size: 11).fontName)

    let navigatorHost = NSHostingView(
      rootView: GitSidebarFileNavigator(
        rows: [],
        selectedPath: nil,
        statistics: [:],
        reviewedPaths: [],
        isEnabled: true,
        select: { _ in }
      )
    )
    navigatorHost.frame = NSRect(x: 0, y: 0, width: 220, height: 160)
    navigatorHost.layoutSubtreeIfNeeded()
    let filterField = firstTextField(in: navigatorHost)
    XCTAssertEqual(filterField?.font?.fontName, IbudoTheme.uiFont(size: 11).fontName)
  }

  private func firstTextField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField { return field }
    return view.subviews.lazy.compactMap { self.firstTextField(in: $0) }.first
  }
}
