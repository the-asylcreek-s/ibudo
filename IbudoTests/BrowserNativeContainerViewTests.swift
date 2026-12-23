import AppKit
import XCTest

/// SwiftUI can keep two copies of a browser pane in the window for a moment, for example while a
/// restored tab is replaced by the live one. The page is one view, so only one copy can hold it.
@MainActor
final class BrowserNativeContainerViewTests: XCTestCase {
  private let page = NSView()
  private let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .titled, backing: .buffered,
    defer: true)

  private func container() -> BrowserNativeContainerView {
    BrowserNativeContainerView(
      hostView: page, onWindowChanged: {}, claimPaneFocus: {}, attemptPendingFocus: { nil })
  }

  func testOutgoingCopyLeavesThePageWithItsReplacement() throws {
    let content = try XCTUnwrap(window.contentView)
    let outgoing = container()
    content.addSubview(outgoing)
    let replacement = container()
    content.addSubview(replacement)
    XCTAssertTrue(page.superview === replacement)

    // SwiftUI updates the outgoing copy once more, then removes it.
    outgoing.host(page)
    XCTAssertTrue(page.superview === replacement)
    outgoing.host(nil)
    outgoing.removeFromSuperview()
    XCTAssertTrue(page.superview === replacement)
  }

  func testCopyThatLeavesGivesThePageBack() throws {
    let content = try XCTUnwrap(window.contentView)
    for dismantles in [true, false] {
      let pane = container()
      content.addSubview(pane)
      let copy = container()
      content.addSubview(copy)
      XCTAssertTrue(page.superview === copy)

      if dismantles { copy.host(nil) }
      copy.removeFromSuperview()
      XCTAssertTrue(page.superview === pane, "dismantles: \(dismantles)")
      pane.host(nil)
      pane.removeFromSuperview()
    }
  }
}
