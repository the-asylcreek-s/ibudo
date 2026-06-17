import IbudoCommands
import IbudoCore
import XCTest

final class HostShortcutPolicyTests: XCTestCase {
  private let policy = HostShortcutPolicy()

  func testStandardMacShortcutsAreAppKitOwned() {
    let expectations: [(Shortcut, StandardMacCommand)] = [
      (Shortcut("cmd-q"), .quit),
      (Shortcut("cmd-h"), .hide),
      (Shortcut("cmd-option-h"), .hideOthers),
      (Shortcut("cmd-m"), .minimize),
    ]

    for (shortcut, command) in expectations {
      XCTAssertEqual(
        policy.resolve(
          request(
            shortcut: shortcut,
            routeDecision: .terminalPassthrough,
            source: .terminalKeyEquivalentQuery
          )
        ),
        .appKit(.standardMacCommand(command)),
        shortcut.normalized
      )
    }
  }

  func testIbudoDispatchStaysHostOwned() {
    let action = ActionRequest(id: "terminal.clear")
    let context = ActionContextSnapshot()

    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-k"),
          routeDecision: .dispatch(action, context),
          source: .terminalKeyEquivalentQuery
        )
      ),
      .dispatch(action, context)
    )
  }

  func testControlCommaRemainsTerminalInput() {
    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("ctrl-,"),
          routeDecision: .terminalPassthrough,
          source: .terminalKeyEquivalentQuery
        )
      ),
      .terminalInput
    )
  }

  func testNativeInputPassthroughKeepsNativeInputOwnership() {
    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-left"),
          routeDecision: .nativeInputPassthrough,
          source: .terminalKeyEquivalentQuery
        )
      ),
      .nativeInput
    )
  }

  func testAppKitPassthroughKeepsAppKitOwnershipWithoutSpecificOwner() {
    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-w"),
          routeDecision: .appKitPassthrough,
          source: .nativeKeyEquivalent
        )
      ),
      .appKit(nil)
    )
  }

  func testHandledRouteOwnersMapToHostOwners() {
    let expectations: [(ShortcutRouteOwner, HostShortcutOwner)] = [
      (.shortcutRecorder, .shortcutRecorder),
      (.modal, .modal),
      (.commandPalette, .commandPalette),
      (.composer, .composer),
    ]

    for (routeOwner, hostOwner) in expectations {
      XCTAssertEqual(
        policy.resolve(
          request(
            shortcut: Shortcut("escape"),
            routeDecision: .handled(routeOwner),
            source: .localKeyDownMonitor
          )
        ),
        .consume(hostOwner)
      )
    }
  }

  func testTerminalQueryMarksDispatchAsHostOwnedWithoutExecutingIt() {
    let action = ActionRequest(id: "settings.open")
    let context = ActionContextSnapshot()

    XCTAssertEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("cmd-,"),
          routeDecision: .dispatch(action, context),
          source: .terminalKeyEquivalentQuery
        )
      ),
      .dispatch(action, context)
    )
  }

  private func request(
    shortcut: Shortcut,
    routeDecision: ShortcutRouteDecision,
    source: HostShortcutSource
  ) -> HostShortcutRequest {
    HostShortcutRequest(
      keyEvent: ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
      routeContext: ShortcutRouteContext(
        activeContexts: [.terminalPane, .workspaceTab, .workspace],
        terminalFocused: true,
        actionContext: ActionContextSnapshot()
      ),
      routeDecision: routeDecision,
      source: source
    )
  }
}
