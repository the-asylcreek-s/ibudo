import AppKit
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class WindowGlassBackgroundTests: XCTestCase {
  func testGlassBackgroundUsesThemeTintAndRegularStyle() throws {
    let view = WindowGlassBackgroundRootView()
    let tintColor = try XCTUnwrap(view.glassEffectView.tintColor?.usingColorSpace(.sRGB))
    let backgroundColor = try XCTUnwrap(IbudoTheme.nsBackground.usingColorSpace(.sRGB))

    XCTAssertEqual(view.glassEffectView.style, .regular)
    XCTAssertEqual(tintColor.redComponent, backgroundColor.redComponent, accuracy: 0.0001)
    XCTAssertEqual(tintColor.greenComponent, backgroundColor.greenComponent, accuracy: 0.0001)
    XCTAssertEqual(tintColor.blueComponent, backgroundColor.blueComponent, accuracy: 0.0001)
    XCTAssertEqual(tintColor.alphaComponent, IbudoTheme.backgroundOpacity, accuracy: 0.0001)
    XCTAssertEqual(view.layer?.backgroundColor, NSColor.clear.cgColor)
    XCTAssertEqual(view.glassEffectView.cornerRadius, 0)
  }

  func testGlassBackgroundCanUseClearStyle() {
    let view = WindowGlassBackgroundRootView()

    view.updateTheme(glassStyle: .clear)

    XCTAssertEqual(view.glassEffectView.style, .clear)
  }

  func testGlassBackgroundCanBeHidden() {
    let view = WindowGlassBackgroundRootView()

    view.updateTheme(glassStyle: .off)

    XCTAssertTrue(view.glassEffectView.isHidden)
  }

  func testGlassBackgroundExtendsUnderTitlebarSafeArea() {
    let view = WindowGlassBackgroundRootView()
    let themeFrame = FakeThemeFrameView(frame: .zero)

    view.updateTitlebarInset(from: themeFrame)

    XCTAssertEqual(view.glassTopOffset, -28)
  }
}

private final class FakeThemeFrameView: NSView {
  override var safeAreaInsets: NSEdgeInsets {
    NSEdgeInsets(top: 28, left: 0, bottom: 0, right: 0)
  }
}
