import AppKit
import XCTest

@testable import IbudoDebug

@MainActor
final class NativeShortcutBridgeTests: XCTestCase {
  func testKeyEquivalentReturnsTrueWhenShortcutRouterHandlesEvent() {
    let event = makeKeyDownEvent(key: "k", modifiers: [.command], keyCode: 40)
    let bridge = NativeShortcutBridge(handler: { handledEvent in
      XCTAssertEqual(handledEvent.keyCode, event.keyCode)
      XCTAssertEqual(
        handledEvent.modifierFlags.intersection(.deviceIndependentFlagsMask),
        event.modifierFlags.intersection(.deviceIndependentFlagsMask))
      return true
    })

    var fallbackCalled = false
    let handled = bridge.handleKeyEquivalent(event) {
      fallbackCalled = true
      return false
    }

    XCTAssertTrue(handled)
    XCTAssertFalse(fallbackCalled)
  }

  func testKeyEquivalentFallsThroughWhenShortcutRouterDoesNotHandleEvent() {
    let event = makeKeyDownEvent(key: "x", modifiers: [.command], keyCode: 7)
    let bridge = NativeShortcutBridge(handler: { _ in false })

    var fallbackCalled = false
    let handled = bridge.handleKeyEquivalent(event) {
      fallbackCalled = true
      return true
    }

    XCTAssertTrue(handled)
    XCTAssertTrue(fallbackCalled)
  }

  func testNonKeyDownFallsThrough() {
    let event = NSEvent.keyEvent(
      with: .keyUp,
      location: .zero,
      modifierFlags: [.command],
      timestamp: 123,
      windowNumber: 0,
      context: nil,
      characters: "k",
      charactersIgnoringModifiers: "k",
      isARepeat: false,
      keyCode: 40)!
    let bridge = NativeShortcutBridge(handler: { _ in
      XCTFail("keyUp should not route through shortcut handler")
      return true
    })

    var fallbackCalled = false
    let handled = bridge.handleKeyEquivalent(event) {
      fallbackCalled = true
      return false
    }

    XCTAssertFalse(handled)
    XCTAssertTrue(fallbackCalled)
  }

  private func makeKeyDownEvent(
    key: String,
    modifiers: NSEvent.ModifierFlags,
    keyCode: UInt16,
    timestamp: TimeInterval = 123
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifiers,
      timestamp: timestamp,
      windowNumber: 0,
      context: nil,
      characters: key,
      charactersIgnoringModifiers: key,
      isARepeat: false,
      keyCode: keyCode)!
  }
}
