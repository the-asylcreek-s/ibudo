import AppKit
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowAppearancePlanComponentTests: XCTestCase {
  func testClearTitlebarBackgroundResolvesToSharedAppSurface() {
    let resolvedBackground = WindowAppearanceController.resolvedTitlebarBackground(for: .clear)

    XCTAssertEqual(resolvedBackground, IbudoTheme.nsBackgroundSurface)
    XCTAssertEqual(
      resolvedBackground.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
    XCTAssertNotEqual(resolvedBackground.alphaComponent, IbudoTheme.nsBackground.alphaComponent)
  }
}
