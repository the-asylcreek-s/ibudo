import AppKit
@testable import IbudoAppShell
import SwiftUI
import XCTest

@MainActor
final class IbudoThemeTests: XCTestCase {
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

  func testPopUpActionItemRunsAndKeepsTheSelection() throws {
    var selected: String?
    var otherChosen = false
    let host = NSHostingView(
      rootView: IbudoPopUpButton(
        selection: "ask",
        options: [
          .option("ask", title: "Ask every time"),
          .separator,
          .action(title: "Other…", perform: { otherChosen = true }),
        ],
        accessibilityLabel: "Downloads",
        onSelect: { selected = $0 }
      )
    )
    host.frame = NSRect(x: 0, y: 0, width: 180, height: 32)
    host.layoutSubtreeIfNeeded()
    let popUp = try XCTUnwrap(firstSubview(of: NSPopUpButton.self, in: host))
    XCTAssertEqual(popUp.itemArray.count, 3)
    XCTAssertTrue(popUp.itemArray[1].isSeparatorItem)

    popUp.selectItem(at: 2)
    _ = popUp.target?.perform(try XCTUnwrap(popUp.action), with: popUp)

    XCTAssertTrue(otherChosen)
    XCTAssertNil(selected)
    XCTAssertEqual(popUp.selectedItem?.title, "Ask every time")
  }

  func testSelectionSizedPopUpIsAsWideAsTheSelectedTitle() throws {
    func width(selecting selection: String, sizesToSelection: Bool) throws -> CGFloat {
      let host = NSHostingView(
        rootView: IbudoPopUpButton(
          selection: selection,
          options: [
            .option("s", title: "System"),
            .option("l", title: "JetBrains Mono"),
          ],
          sizesToSelection: sizesToSelection, accessibilityLabel: "Font", onSelect: { _ in })
      )
      host.layoutSubtreeIfNeeded()
      return try XCTUnwrap(firstSubview(of: NSPopUpButton.self, in: host)).intrinsicContentSize.width
    }
    let short = try width(selecting: "s", sizesToSelection: true)
    let long = try width(selecting: "l", sizesToSelection: true)
    XCTAssertLessThan(short, long)
    XCTAssertEqual(long, try width(selecting: "l", sizesToSelection: false), accuracy: 1)
    XCTAssertEqual(try width(selecting: "s", sizesToSelection: false), long, accuracy: 1)
  }

  func testSelectionSizedPopUpCapsALongTitle() throws {
    let host = NSHostingView(
      rootView: IbudoPopUpButton(
        selection: "l",
        options: [.option("l", title: "A Very Long Installed Font Family Name That Keeps Going")],
        sizesToSelection: true, accessibilityLabel: "Font", onSelect: { _ in })
    )
    host.layoutSubtreeIfNeeded()
    let popUp = try XCTUnwrap(firstSubview(of: NSPopUpButton.self, in: host))
    XCTAssertEqual(popUp.intrinsicContentSize.width, IbudoTheme.scaled(220))
  }

  private func firstSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    return view.subviews.lazy.compactMap { self.firstSubview(of: type, in: $0) }.first
  }
}
