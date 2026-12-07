import AppKit
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitHubCreatePullRequestKeyboardTests: XCTestCase {
  private static var retainedWindows: [NSWindow] = []

  func testTabMonitorRejectsOtherWindowsAndMarkedText() throws {
    let window = NSWindow()
    let otherWindow = NSWindow()
    window.isReleasedWhenClosed = false
    otherWindow.isReleasedWhenClosed = false
    defer {
      Self.retainedWindows.append(contentsOf: [window, otherWindow])
      window.close()
      otherWindow.close()
    }
    let editor = NSTextView()
    window.contentView = editor
    XCTAssertTrue(window.makeFirstResponder(editor))
    let monitor = GitHubCreatePullRequestTabFocusMonitor()
    monitor.window = window
    var moves = 0
    monitor.onMoveFocus = { _, _ in
      moves += 1
      return true
    }
    func backtab(in target: NSWindow) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
          windowNumber: target.windowNumber, context: nil, characters: "\u{19}",
          charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48))
    }
    let foreignEvent = try backtab(in: otherWindow)
    XCTAssertTrue(monitor.handle(foreignEvent) === foreignEvent)
    XCTAssertEqual(moves, 0)

    editor.setMarkedText(
      "a", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let localEvent = try backtab(in: window)
    XCTAssertTrue(monitor.handle(localEvent) === localEvent)
    XCTAssertEqual(moves, 0)
    editor.unmarkText()
    XCTAssertNil(monitor.handle(localEvent))
    XCTAssertEqual(moves, 1)
  }

  func testStoppedTabMonitorReleasesFocusCallbackOwner() {
    let monitor = GitHubCreatePullRequestTabFocusMonitor()
    var owner: NSObject? = NSObject()
    weak var retainedOwner = owner
    monitor.onMoveFocus = { [owner] _, _ in owner != nil }
    owner = nil
    XCTAssertNotNil(retainedOwner)

    monitor.stop()

    XCTAssertNil(retainedOwner)
  }

}
