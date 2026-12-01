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

  func testAppKitMenusPopUpsAndSegmentedControlsUseUIFont() {
    var invoked = false
    let menu = IbudoAppKitMenu.makeMenu(
      items: [
        .separator,
        .action(title: "Check Out as Local Branch", isSelected: true) { invoked = true },
        .separator,
        .separator,
        .action(title: "Disabled", isEnabled: false) {},
        .separator,
        .submenu(title: "Open in nvim", items: [.action(title: "Vertical Split") {}]),
        .separator,
      ],
      fontSize: 13
    )
    let expected13 = IbudoTheme.uiFont(size: 13).fontName
    XCTAssertEqual(menu.font?.fontName, expected13)
    XCTAssertEqual(menu.items.count, 5)
    XCTAssertEqual(menu.items.first?.state, .on)
    XCTAssertEqual(menu.items[2].isEnabled, false)
    XCTAssertEqual(menu.items.last?.submenu?.font?.fontName, expected13)
    if let first = menu.items.first, let action = first.action {
      _ = first.target?.perform(action, with: first)
    }
    XCTAssertTrue(invoked)

    var selectedPopUpValue: String?
    let popUpHost = NSHostingView(
      rootView: IbudoPopUpButton(
        selection: "main",
        options: [
          .sectionHeader("Branches"),
          .option("main", title: "origin/main"),
          .option("locked", title: "origin/locked", isEnabled: false),
        ],
        fontSize: 12,
        accessibilityLabel: "Base branch",
        accessibilityIdentifier: "test-popup",
        onSelect: { selectedPopUpValue = $0 }
      )
    )
    popUpHost.frame = NSRect(x: 0, y: 0, width: 180, height: 32)
    popUpHost.layoutSubtreeIfNeeded()
    let expected12 = IbudoTheme.uiFont(size: 12).fontName
    let popUp = firstSubview(of: NSPopUpButton.self, in: popUpHost)
    XCTAssertEqual(popUp?.font?.fontName, expected12)
    XCTAssertEqual(popUp?.menu?.font?.fontName, expected12)
    XCTAssertEqual(popUp?.selectedItem?.title, "origin/main")
    XCTAssertEqual(popUp?.itemArray.last?.isEnabled, false)

    popUpHost.rootView = IbudoPopUpButton(
      selection: "refs/remotes/origin/main",
      options: [
        .sectionHeader("Branches"),
        .option("refs/remotes/origin/main", title: "origin/main"),
        .option("locked", title: "origin/locked", isEnabled: false),
      ],
      fontSize: 12,
      accessibilityLabel: "Base branch",
      accessibilityIdentifier: "test-popup",
      onSelect: { selectedPopUpValue = $0 }
    )
    popUpHost.layoutSubtreeIfNeeded()
    XCTAssertEqual(popUp?.selectedItem?.title, "origin/main")
    if let popUp, let action = popUp.action {
      _ = popUp.target?.perform(action, with: popUp)
    }
    XCTAssertEqual(selectedPopUpValue, "refs/remotes/origin/main")

    let segHost = NSHostingView(
      rootView: IbudoSegmentedControl(
        selection: false,
        segments: [(false, "Activity"), (true, "Diagnostics")],
        fontSize: 12,
        accessibilityLabel: "Activity view",
        onSelect: { _ in }
      )
    )
    segHost.frame = NSRect(x: 0, y: 0, width: 220, height: 32)
    segHost.layoutSubtreeIfNeeded()
    let segmented = firstSubview(of: NSSegmentedControl.self, in: segHost)
    XCTAssertEqual(segmented?.font?.fontName, expected12)
  }

  private func firstTextField(in view: NSView) -> NSTextField? {
    firstSubview(of: NSTextField.self, in: view)
  }

  private func firstSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    return view.subviews.lazy.compactMap { self.firstSubview(of: type, in: $0) }.first
  }
}
