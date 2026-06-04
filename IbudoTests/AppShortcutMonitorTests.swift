import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShortcutMonitorTests: XCTestCase {
  func testDispatchDecisionConsumesEvent() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)
    let monitor = AppShortcutMonitor { _, _ in
      .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
    }

    XCTAssertNil(monitor.handle(event))
  }

  func testPassthroughDecisionKeepsEvent() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)
    let monitor = AppShortcutMonitor { _, _ in
      .appKitPassthrough
    }

    XCTAssertIdentical(monitor.handle(event), event)
  }

  private func keyDown(
    characters: String,
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      ))
  }
}
