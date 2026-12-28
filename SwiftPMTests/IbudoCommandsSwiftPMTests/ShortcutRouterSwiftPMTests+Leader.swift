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
  func returnDispatchesCompleteLeaderPrefixThatAlsoStartsLongerSequence() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()
    let workspace = LeaderPendingState(activeContexts: [.workspace], enteredStrokes: ["w"])

    expectEqual(
      routeLeaderKeys(["ctrl-.", "w"], router: router, session: &session),
      ShortcutRouteResult(
        decision: .handled(.leader), effects: [.scheduleLeaderTimeout], pendingState: workspace)
    )
    expectEqual(
      routeLeaderKeys(["return"], router: router, session: &session),
      ShortcutRouteResult(
        decision: .dispatch(ActionRequest(id: "pane.focus_left"), ActionContextSnapshot()),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
    expectEqual(session.pendingState, nil)
  }

  @Test
  func backspacePopsOneLeaderKeyThenCancelsAtTheLeader() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()
    _ = routeLeaderKeys(["ctrl-.", "p"], router: router, session: &session)

    expectEqual(
      routeLeaderKeys(["backspace"], router: router, session: &session),
      ShortcutRouteResult(
        decision: .handled(.leader),
        effects: [.scheduleLeaderTimeout],
        pendingState: LeaderPendingState(activeContexts: [.workspace], enteredStrokes: [])
      )
    )
    expectEqual(
      routeLeaderKeys(["backspace"], router: router, session: &session),
      ShortcutRouteResult(decision: .handled(.leader), effects: [.cancelLeaderTimeout])
    )
    expectEqual(session.pendingState, nil)
  }

  @Test
  func leaderContinuationsGroupLongerSequencesByNextKey() throws {
    let router = try leaderRouter()
    let top = router.leaderContinuations(
      for: LeaderPendingState(activeContexts: [.workspace], enteredStrokes: []))

    expectEqual(top.map(\.key).sorted(), ["p", "w", "x"])
    expectEqual(top.first { $0.key == "w" }?.request?.id, "pane.focus_left")
    expectEqual(top.first { $0.key == "w" }?.followUpActionIDs, ["pane.focus_right"])
    expectEqual(top.first { $0.key == "p" }?.request, nil)
    expectEqual(top.first { $0.key == "p" }?.followUpActionIDs, ["workspace_tab.create"])
    expectEqual(top.first { $0.key == "x" }?.followUpActionIDs, [])

    expectEqual(
      router.leaderContinuations(
        for: LeaderPendingState(activeContexts: [.workspace], enteredStrokes: ["p"])
      ).map(\.key),
      ["c"]
    )
  }

  @Test
  func leaderContinuationsCarryTheKeymapGroupNameFromAnActiveContext() throws {
    var keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspaceTab, sequence: LeaderSequence(keys: ["p", "c"]),
          value: .action("workspace_tab.create", payload: [:])))
    ])
    keymap.leaderGroups = [
      LeaderKeymapGroup(context: .workspace, sequence: LeaderSequence(keys: ["p"]), name: "New Pane"),
      LeaderKeymapGroup(context: .browserPane, sequence: LeaderSequence(keys: ["p"]), name: "Hidden"),
    ]
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: keymap,
        configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
        registry: try ActionRegistry.builtIns()
      ).map)

    let continuations = router.leaderContinuations(
      for: LeaderPendingState(activeContexts: [.workspaceTab, .workspace], enteredStrokes: []))

    expectEqual(continuations.map(\.key), ["p"])
    expectEqual(continuations.first?.groupName, "New Pane")
  }

  @Test
  func keymapBindingsOnBackspaceAndReturnWinOverLeaderEditingKeys() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .workspace, sequence: LeaderSequence(keys: ["w"]),
              value: .action("pane.focus_left", payload: [:]))),
          .leader(
            LeaderKeymapBinding(
              context: .workspace, sequence: LeaderSequence(keys: ["w", "return"]),
              value: .action("pane.focus_right", payload: [:]))),
          .leader(
            LeaderKeymapBinding(
              context: .workspace, sequence: LeaderSequence(keys: ["backspace"]),
              value: .action("terminal.reload_config", payload: [:]))),
        ]),
        configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
        registry: try ActionRegistry.builtIns()
      ).map)
    var session = LeaderRoutingSession()

    expectEqual(
      routeLeaderKeys(["ctrl-.", "backspace"], router: router, session: &session)?.decision,
      .dispatch(ActionRequest(id: "terminal.reload_config"), ActionContextSnapshot()))
    expectEqual(
      routeLeaderKeys(["ctrl-.", "w", "return"], router: router, session: &session)?.decision,
      .dispatch(ActionRequest(id: "pane.focus_right"), ActionContextSnapshot()))
  }

  private func routeLeaderKeys(
    _ keys: [String], router: ShortcutRouter, session: inout LeaderRoutingSession
  ) -> ShortcutRouteResult? {
    var result: ShortcutRouteResult?
    for key in keys {
      result = router.route(
        ShortcutKeyEvent(shortcut: Shortcut(key), isTextInput: key.count == 1),
        context: .leaderWorkspace,
        session: &session
      )
    }
    return result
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
        effects: [.cancelLeaderTimeout, .rejectLeaderKey],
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
        decision: .dispatch(ActionRequest(id: "terminal.reload_config"), ActionContextSnapshot()),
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
