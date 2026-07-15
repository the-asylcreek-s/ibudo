import AppKit
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowAppearancePlanComponentTests: XCTestCase {
  func testDefaultPlanIsLiquidGlassReady() {
    let plan = WindowAppearancePlan.default

    XCTAssertEqual(plan.title, "Ibudo")
    XCTAssertFalse(plan.isOpaque)
    XCTAssertTrue(plan.prefersLiquidGlass)
    XCTAssertEqual(plan.backgroundColor, NSColor.clear)
    XCTAssertEqual(plan.titlebarTabChrome, .appManagedTabs)
  }

  func testClearTitlebarBackgroundResolvesToSharedAppSurface() {
    let resolvedBackground = WindowAppearanceController.resolvedTitlebarBackground(for: .clear)

    XCTAssertEqual(resolvedBackground, IbudoTheme.nsBackgroundSurface)
    XCTAssertEqual(
      resolvedBackground.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
    XCTAssertNotEqual(resolvedBackground.alphaComponent, IbudoTheme.nsBackground.alphaComponent)
  }
}
