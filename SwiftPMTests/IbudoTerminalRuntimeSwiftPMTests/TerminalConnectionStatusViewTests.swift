import AppKit
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class TerminalConnectionStatusViewTests: XCTestCase {
  func testStatusHidesTerminalFrameAndFollowsHostReattachment() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath)
    let terminal = IbudoGhosttyTerminalView(frame: .zero, paneContentID: "status", adapter: adapter)
    let status = NSView()
    terminal.showConnectionStatus(status)
    XCTAssertTrue(terminal.isHidden)
    XCTAssertNil(status.superview)

    let firstHost = NSView()
    firstHost.addSubview(terminal)
    XCTAssertTrue(status.superview === firstHost)
    XCTAssertFalse(status.isHiddenOrHasHiddenAncestor)
    XCTAssertFalse(status.isDescendant(of: terminal))

    terminal.removeFromSuperview()
    XCTAssertNil(status.superview)
    XCTAssertTrue(firstHost.subviews.isEmpty)
    XCTAssertTrue(firstHost.constraints.isEmpty)

    let nextHost = NSView()
    nextHost.addSubview(terminal)
    XCTAssertTrue(status.superview === nextHost)
    XCTAssertTrue(terminal.isHidden)

    terminal.showConnectionStatus(nil)
    XCTAssertFalse(terminal.isHidden)
    XCTAssertNil(status.superview)
    XCTAssertEqual(nextHost.subviews, [terminal])
    XCTAssertTrue(nextHost.constraints.isEmpty)
  }

  func testClearingStatusReturnsTheKeyboardThePaneHadWhenItWasHidden() {
    let (window, terminal) = hostedTerminal()
    XCTAssertTrue(window.makeFirstResponder(terminal))

    terminal.showConnectionStatus(NSView())
    XCTAssertTrue(window.firstResponder === window)
    // A second message during the same outage must not forget who had the keyboard.
    terminal.showConnectionStatus(NSView())
    terminal.showConnectionStatus(nil)

    XCTAssertTrue(window.firstResponder === terminal)
  }

  func testClearingStatusLeavesTheKeyboardWithWhateverTookItMeanwhile() {
    let (window, terminal) = hostedTerminal()
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    window.contentView?.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(terminal))

    terminal.showConnectionStatus(NSView())
    XCTAssertTrue(window.makeFirstResponder(field))
    terminal.showConnectionStatus(nil)

    XCTAssertFalse(window.firstResponder === terminal)
  }

  func testClearingStatusDoesNotTakeAKeyboardThePaneNeverHad() {
    let (window, terminal) = hostedTerminal()
    XCTAssertTrue(window.makeFirstResponder(nil))

    terminal.showConnectionStatus(NSView())
    terminal.showConnectionStatus(nil)

    XCTAssertTrue(window.firstResponder === window)
  }

  func testStatusOverAScreenLeavesTheTerminalVisibleWithItsKeyboard() {
    let (window, terminal) = hostedTerminal()
    XCTAssertTrue(window.makeFirstResponder(terminal))
    let frame = terminal.frame
    let strip = NSView()

    terminal.showConnectionStatus(strip, overScreen: true)
    terminal.superview?.layoutSubtreeIfNeeded()

    XCTAssertFalse(terminal.isHidden)
    XCTAssertTrue(window.firstResponder === terminal)
    XCTAssertEqual(terminal.frame, frame)
    XCTAssertTrue(strip.superview === terminal.superview)
  }

  private func hostedTerminal() -> (NSWindow, IbudoGhosttyTerminalView) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath)
    let terminal = IbudoGhosttyTerminalView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), paneContentID: "status", adapter: adapter)
    window.contentView?.addSubview(terminal)
    return (window, terminal)
  }

  func testReplacingStatusRemovesOldViewAndKeepsPaneBounds() {
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath)
    let frame = NSRect(x: 20, y: 30, width: 400, height: 300)
    let host = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
    let terminal = IbudoGhosttyTerminalView(frame: frame, paneContentID: "status", adapter: adapter)
    host.addSubview(terminal)
    let previous = NSView()
    terminal.showConnectionStatus(previous)
    let replacement = NSView()
    terminal.showConnectionStatus(replacement)
    host.layoutSubtreeIfNeeded()

    XCTAssertNil(previous.superview)
    XCTAssertEqual(host.subviews, [terminal, replacement])
    XCTAssertEqual(replacement.frame, terminal.frame)
    XCTAssertFalse(
      host.constraints.contains { $0.firstItem === previous || $0.secondItem === previous })
    XCTAssertTrue(terminal.isHidden)
    XCTAssertFalse(replacement.isHiddenOrHasHiddenAncestor)
  }
}
