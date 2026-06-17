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

  func testPaletteNavigationPassthroughKeepsEventForFocusedSearchField() throws {
    let event = try keyDown(characters: "\u{F701}", keyCode: 125)
    let monitor = AppShortcutMonitor { _, _ in
      .nativeInputPassthrough
    }

    XCTAssertIdentical(monitor.handle(event), event)
  }

  func testPaletteOwnedShortcutIsConsumedBeforeFocusReachesSearchField() throws {
    let event = try keyDown(characters: "\u{1b}", keyCode: 53)
    let router = ShortcutRouter(map: EffectiveShortcutMap())
    let monitor = AppShortcutMonitor { _, keyEvent in
      router.route(
        keyEvent,
        context: ShortcutRouteContext(
          activeContexts: [.commandPalette, .workspace],
          commandPaletteOpen: true,
          actionContext: ActionContextSnapshot()
        )
      )
    }

    XCTAssertNil(monitor.handle(event))
  }

  func testPaletteFocusedTextInputPassthroughIsPreserved() throws {
    let event = try keyDown(characters: "a", keyCode: 0)
    let router = ShortcutRouter(map: EffectiveShortcutMap())
    let monitor = AppShortcutMonitor { _, keyEvent in
      router.route(
        keyEvent,
        context: ShortcutRouteContext(
          activeContexts: [.commandPalette, .workspace],
          commandPaletteOpen: true,
          nativeTextInputFocused: true,
          actionContext: ActionContextSnapshot()
        )
      )
    }

    XCTAssertIdentical(monitor.handle(event), event)
  }

  func testRouteContextIncludesInjectedShellActionContext() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        ActionContextSnapshot(
          focusedPane: PaneActionContext(
            id: "pane-1", index: 0, kind: .terminal, title: "Terminal"),
          activePanelMode: .git,
          selectedPanelItemID: "file-1"
        )
      })

    XCTAssertEqual(context.actionContext.focusedPane?.id, "pane-1")
    XCTAssertEqual(context.actionContext.activePanelMode, .git)
    XCTAssertEqual(context.actionContext.selectedPanelItemID, "file-1")
    XCTAssertEqual(context.activeContexts, [.terminalPane, .gitPanel, .workspaceTab, .workspace])
    XCTAssertTrue(context.terminalFocused)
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
