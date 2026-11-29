import AppKit
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowAppearancePlanComponentTests: XCTestCase {
  func testAppManagedTabsAccessoryFitsAfterWindowControls() throws {
    let recorder = InMemoryLifecycleRecorder()
    let controller = WindowAppearanceController(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let tabs = (1...20).map { index in
      WorkspaceTabStripItem(
        id: WorkspaceTabID("tab-\(index)"),
        index: index,
        title: "Tab \(index)",
        isSelected: index == 1
      )
    }
    controller.apply(
      .default,
      to: window,
      workspaceTabStripModel: {
        WorkspaceTabStripModel(tabs: tabs, selectedTabID: "tab-1")
      }
    )

    let accessory = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)
    window.contentView?.superview?.layoutSubtreeIfNeeded()
    let accessoryRect = accessory.view.convert(accessory.view.bounds, to: nil)
    XCTAssertGreaterThan(accessoryRect.minX, 0)
    XCTAssertLessThanOrEqual(accessoryRect.maxX, window.frame.width)
    XCTAssertEqual(accessory.preferredContentSize.width, accessoryRect.width)
  }

  func testClearTitlebarBackgroundResolvesToSharedAppSurface() {
    let resolvedBackground = WindowAppearanceController.resolvedTitlebarBackground(for: .clear)

    XCTAssertEqual(resolvedBackground, IbudoTheme.nsBackgroundSurface)
    XCTAssertEqual(
      resolvedBackground.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
    XCTAssertNotEqual(resolvedBackground.alphaComponent, IbudoTheme.nsBackground.alphaComponent)
  }
}
