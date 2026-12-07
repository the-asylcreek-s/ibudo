import AppKit
@testable import IbudoAppShell
import SwiftUI
import XCTest

@MainActor
final class SettingsAppearanceTests: XCTestCase {
  func testExistingAndNewNativeBackgroundsObserveAppearanceAndRollback() throws {
    let appearance = AppAppearanceState.shared
    let originalOpacity = appearance.opacity
    let originalGlass = appearance.glass
    defer { appearance.apply(opacity: originalOpacity, glass: originalGlass) }
    appearance.apply(opacity: 0.5, glass: "regular")
    let first = WindowGlassBackgroundRootView()
    let second = WindowGlassBackgroundRootView()

    appearance.apply(opacity: 0.72, glass: "clear")
    let newBackground = WindowGlassBackgroundRootView()
    for view in [first, second, newBackground] {
      XCTAssertEqual(view.glassEffectView.tintColor?.alphaComponent ?? -1, 0.72, accuracy: 0.001)
      XCTAssertEqual(view.glassEffectView.style, .clear)
    }

    appearance.apply(opacity: 0.5, glass: "regular")
    for view in [first, second, newBackground] {
      XCTAssertEqual(view.glassEffectView.tintColor?.alphaComponent ?? -1, 0.5, accuracy: 0.001)
      XCTAssertEqual(view.glassEffectView.style, .regular)
    }
  }

  func testGlassOffUsesConfiguredBackgroundWithoutGlass() throws {
    let appearance = AppAppearanceState.shared
    let originalOpacity = appearance.opacity
    let originalGlass = appearance.glass
    defer { appearance.apply(opacity: originalOpacity, glass: originalGlass) }
    let view = WindowGlassBackgroundRootView()

    appearance.apply(opacity: 0.65, glass: "off")

    XCTAssertTrue(view.glassEffectView.isHidden)
    XCTAssertEqual(try XCTUnwrap(view.layer?.backgroundColor).alpha, 0.65, accuracy: 0.001)
    XCTAssertEqual(IbudoTheme.nsBackgroundSurface.alphaComponent, 0.65, accuracy: 0.001)
  }
}
