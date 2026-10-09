import IbudoCommands
import IbudoCore
import IbudoStorage
import Testing

extension ShortcutRouterSwiftPMTests {
  @Test
  func configuredLeaderStartsPendingOnlyAfterEarlierOwnersDecline() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()
    let leader = ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false)

    expectEqual(
      router.route(leader, context: .shortcutRecorderActive, session: &session).decision,
      .handled(.shortcutRecorder)
    )
    expectEqual(session.pendingState, nil)

    expectEqual(
      router.route(leader, context: .leaderWorkspace, session: &session),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.scheduleLeaderTimeout],
        pendingState: LeaderPendingState(
          activeContexts: [.workspace],
          enteredStrokes: []
        )
      )
    )
  }

  @Test
  func configuredLeaderIsUsedAndDefaultControlCommaIsNotSpecial() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .leaderWorkspace,
        session: &session
      ).decision,
      .handled(.leader)
    )

    _ = router.cancelPendingLeader(
      because: .focusChanged,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
        context: .leaderTerminalFocused,
        session: &session
      ).decision,
      .terminalPassthrough
    )
    expectEqual(session.pendingState, nil)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
        context: .sshFocused,
        session: &session
      ).decision,
      .terminalPassthrough
    )
  }

  @Test
  func terminalFocusedWorkspaceLeaderConsumesConfiguredLeaderBeforePassthrough() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .leaderTerminalFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.scheduleLeaderTimeout],
        pendingState: LeaderPendingState(
          activeContexts: [.terminalPane, .workspaceTab, .workspace],
          enteredStrokes: []
        )
      )
    )
  }

  @Test
  func noActiveLeaderBindingFallsBackToExistingTerminalRouting() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .terminalWithoutLeaderBinding,
        session: &session
      ).decision,
      .terminalPassthrough
    )
    expectEqual(session.pendingState, nil)
  }

  @Test
  func nativeInputAndMarkedTextDoNotStartOrAdvancePendingLeaderState() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .nativeInputFocused,
        session: &session
      ).decision,
      .nativeInputPassthrough
    )
    expectEqual(session.pendingState, nil)

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("w"), isTextInput: true),
        context: .markedTextInTerminal,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .nativeInputPassthrough,
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
        context: .nativeInputFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .nativeInputPassthrough,
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func pendingLeaderCancelsWhenShortcutRecorderTakesOver() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("w"), isTextInput: true),
        context: .shortcutRecorderActive,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.shortcutRecorder),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func pendingLeaderCancelsWhenModalTakesOver() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut(ShortcutKeyName.escape), isTextInput: false),
        context: .modalOpen,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.modal),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func pendingLeaderCancelsWhenCommandPaletteTakesOver() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut(ShortcutKeyName.downArrow), isTextInput: false),
        context: .paletteOpen,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.commandPalette),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test(arguments: ["cmd-q", "cmd-h", "cmd-option-h", "cmd-m"], [false, true])
  func pendingLeaderPreservesPaletteSystemCommands(
    shortcut: String,
    hasMarkedText: Bool
  ) throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()
    let started = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )
    expectEqual(started.effects, [.scheduleLeaderTimeout])
    try #require(session.pendingState != nil)

    let context = ShortcutRouteContext(
      activeContexts: [.commandPalette, .workspace],
      commandPaletteOpen: true,
      nativeTextInputFocused: true,
      firstResponderHasMarkedText: hasMarkedText,
      actionContext: ActionContextSnapshot()
    )
    let result = router.route(
      ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
      context: context,
      session: &session
    )

    expectEqual(result.decision, .appKitPassthrough)
    expectEqual(result.effects, [.cancelLeaderTimeout])
    expectEqual(result.pendingState, nil)
    expectEqual(session.pendingState, nil)
  }

  @Test
  func pendingLeaderCancelsWhenComposerTakesOver() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-return"), isTextInput: false),
        context: .composerFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .dispatch(
          ActionRequest(id: "composer.send"), ShortcutRouteContext.composerFocused.actionContext),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func pendingLeaderCancelsWithoutConsumingPrintableComposerInput() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
        context: .composerFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .appKitPassthrough,
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func unambiguousCompleteLeaderSequenceDispatchesImmediately() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
        context: .leaderWorkspace,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .dispatch(ActionRequest(id: "pane.focus_right"), ActionContextSnapshot()),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func completeLeaderPrefixWaitsUntilNextKeyOrTimeout() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("w"), isTextInput: true),
        context: .leaderWorkspace,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.scheduleLeaderTimeout],
        pendingState: LeaderPendingState(
          activeContexts: [.workspace],
          enteredStrokes: ["w"]
        )
      )
    )

    expectEqual(
      router.timeout(session: &session, actionContext: ActionContextSnapshot()),
      ShortcutRouteResult(
        decision: .dispatch(ActionRequest(id: "pane.focus_left"), ActionContextSnapshot()),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func incompleteLeaderPrefixWaitsThenCancelsOnTimeout() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("p"), isTextInput: true),
        context: .leaderWorkspace,
        session: &session
      ).pendingState?.enteredStrokes,
      ["p"]
    )

    expectEqual(
      router.timeout(session: &session, actionContext: ActionContextSnapshot()),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func nonMatchingLeaderKeyCancelsAndConsumesPendingSequence() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderTerminalFocused,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("z"), isTextInput: true),
        context: .leaderTerminalFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func escapeAndPureCancellationSignalsCancelPendingLeaderState() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut(ShortcutKeyName.escape), isTextInput: false),
        context: .leaderWorkspace,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )

    let cancellationContexts: [LeaderRoutingCancellationContext] = [
      .focusChanged,
      .modalActivated,
      .commandPaletteActivated,
      .nativeTextInputFocused,
      .firstResponderMarkedText,
      .activeContextsChanged,
      .appDeactivated,
      .keyWindowChanged,
    ]

    for cancellationContext in cancellationContexts {
      _ = router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .leaderWorkspace,
        session: &session
      )

      expectEqual(
        router.cancelPendingLeader(
          because: cancellationContext,
          session: &session
        ),
        ShortcutRouteResult(
          decision: .handled(.leader),
          effects: [.cancelLeaderTimeout],
          pendingState: nil
        ),
        "\(cancellationContext)"
      )
    }
  }

  @Test
  func sshPaneOwnsSshLeaderBindingsAndDoesNotReplayCanceledKeys() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .sshFocused,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("s"), isTextInput: true),
        context: .sshFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .dispatch(ActionRequest(id: "terminal.clear"), ActionContextSnapshot()),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .sshFocused,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("z"), isTextInput: true),
        context: .sshFocused,
        session: &session
      ).decision,
      .handled(.leader)
    )
  }

  @Test
  func disabledTerminalAndSshLeaderBindingsBlockBroaderFallback() throws {
    let router = try leaderRouterWithDisabledTerminalAndSshBindings()
    var terminalSession = LeaderRoutingSession()
    var sshSession = LeaderRoutingSession()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .leaderTerminalFocused,
        session: &terminalSession
      ).decision,
      .terminalPassthrough
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
        context: .sshFocused,
        session: &sshSession
      ).decision,
      .terminalPassthrough
    )
  }
}
