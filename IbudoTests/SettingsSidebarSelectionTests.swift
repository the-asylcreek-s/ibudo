import AppKit
import IbudoAppShell
import IbudoCore
import XCTest

/// AppKit adds a `.selection` material view to a selected source-list row, which draws a second
/// grey pill behind the accent one. The test checks that view is hidden and that the row renders
/// only the translucent accent pill: transparent in the margin, 25% inside.
@MainActor
final class SettingsSidebarSelectionTests: XCTestCase {
  private var originalFonts: ResolvedFonts!

  override func setUp() {
    originalFonts = FontState.shared.fonts
  }

  override func tearDown() {
    FontState.shared.apply(originalFonts)
  }

  func testSelectedRowDrawsOnlyTheAccentPill() throws {
    for size in [13.0, 20.0] {
      var fonts = originalFonts!
      fonts.uiSize = size
      FontState.shared.apply(fonts)
      for focused in [true, false] {
        let sidebar = SettingsSidebarController(navigation: SettingsNavigationModel())
        let window = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.titled],
          backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.layoutIfNeeded()
        window.makeFirstResponder(focused ? sidebar.tableView : nil)
        let table = sidebar.tableView
        let context = "size \(size), focused \(focused)"

        for row in [0, 1, 0] {
          table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          window.displayIfNeeded()
          for index in 0..<table.numberOfRows {
            let rowView = try XCTUnwrap(table.rowView(atRow: index, makeIfNecessary: true))
            let materials = rowView.subviews.compactMap { $0 as? NSVisualEffectView }
            XCTAssertTrue(materials.allSatisfy(\.isHidden), "\(context), row \(index)")
          }
        }

        table.refreshTheme()
        let selected = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: true))
        XCTAssertTrue(
          selected.subviews.compactMap { $0 as? NSVisualEffectView }.allSatisfy(\.isHidden), context
        )
        try assertAccentPill(in: selected, context: context)
      }
    }
  }

  /// The row paints the pill itself: transparent in the margin, tinted inside.
  private func assertAccentPill(in row: NSTableRowView, context: String) throws {
    let rep = try XCTUnwrap(row.bitmapImageRepForCachingDisplay(in: row.bounds))
    row.cacheDisplay(in: row.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / row.bounds.width
    let margin = IbudoTheme.scaled(10)
    let y = rep.pixelsHigh / 2
    let outside = try XCTUnwrap(rep.colorAt(x: Int((margin / 2) * scale), y: y))
    let inside = try XCTUnwrap(rep.colorAt(x: Int((margin + 2) * scale), y: y))
    XCTAssertEqual(outside.alphaComponent, 0, accuracy: 0.01, context)
    XCTAssertEqual(inside.alphaComponent, 0.25, accuracy: 0.05, context)
  }
}
