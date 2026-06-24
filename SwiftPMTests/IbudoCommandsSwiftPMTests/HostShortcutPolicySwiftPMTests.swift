import IbudoCommands
import IbudoCore
import Testing

struct HostShortcutPolicySwiftPMTests {
  private let policy = HostShortcutPolicy()

  @Test
  func standardMacShortcutsAreAppKitOwned() {
    let expectations: [(Shortcut, StandardMacCommand)] = [
      (Shortcut("cmd-q"), .quit),
      (Shortcut("cmd-h"), .hide),
      (Shortcut("cmd-option-h"), .hideOthers),
      (Shortcut("cmd-m"), .minimize),
    ]

    for (shortcut, command) in expectations {
      expectEqual(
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

  @Test
  func ibudoDispatchStaysHostOwned() {
    let action = ActionRequest(id: "terminal.clear")
    let context = ActionContextSnapshot()

    expectEqual(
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

  @Test
  func controlCommaRemainsTerminalInput() {
    expectEqual(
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

  @Test
  func consumedLeaderDecisionStaysAppOwned() {
    expectEqual(
      policy.resolve(
        request(
          shortcut: Shortcut("ctrl-."),
          routeDecision: .handled(.leader),
          source: .terminalKeyEquivalentQuery
        )
      ),
      .consume(.leader)
    )
  }

  @Test
  func nativeInputPassthroughKeepsNativeInputOwnership() {
    expectEqual(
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

  @Test
  func appKitPassthroughKeepsAppKitOwnershipWithoutSpecificOwner() {
    expectEqual(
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

  @Test
  func handledRouteOwnersMapToHostOwners() {
    let expectations: [(ShortcutRouteOwner, HostShortcutOwner)] = [
      (.shortcutRecorder, .shortcutRecorder),
      (.modal, .modal),
      (.commandPalette, .commandPalette),
      (.composer, .composer),
      (.leader, .leader),
    ]

    for (routeOwner, hostOwner) in expectations {
      expectEqual(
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

  @Test
  func terminalQueryMarksDispatchAsHostOwnedWithoutExecutingIt() {
    let action = ActionRequest(id: "settings.open")
    let context = ActionContextSnapshot()

    expectEqual(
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
