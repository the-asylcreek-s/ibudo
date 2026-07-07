import IbudoCommands
import IbudoCore
import IbudoStorage
import Testing

struct ShortcutRouterSwiftPMTests {
  @Test
  func workspaceShortcutCanClaimFromTerminalFocus() throws {
    let decision = try defaultRouter().route(
      ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
      context: .terminalFocused
    )

    expectEqual(
      decision,
      .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
    )
  }

  @Test
  func workspaceTabPaneFocusInSlotShortcutClaimsFromTerminalFocus() throws {
    let decision = try defaultRouter().route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-1"), isTextInput: false),
      context: .terminalFocused
    )

    expectEqual(
      decision,
      .dispatch(
        ActionRequest(id: "pane.focus_in_slot", payload: ["index": .number(1)]),
        ActionContextSnapshot()
      )
    )
  }

  @Test
  func terminalShortcutClaimsOnlyWhenTerminalContextIsFocused() throws {
    let router = try defaultRouter()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        context: .terminalFocused
      ),
      .dispatch(ActionRequest(id: "terminal.clear"), ActionContextSnapshot())
    )
    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        context: .workspaceOnly
      ),
      .appKitPassthrough
    )
  }

  @Test
  func sSHPaneInheritsTerminalShortcutContext() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("cmd-k"),
            value: .action("terminal.clear", payload: [:])
          )
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        context: ShortcutRouteContext(
          activeContexts: [.sshPane, .terminalPane, .workspace],
          terminalFocused: true,
          actionContext: ActionContextSnapshot()
        )
      ),
      .dispatch(ActionRequest(id: "terminal.clear"), ActionContextSnapshot())
    )
  }

  @Test
  func unboundTerminalKeyPassesThroughToTerminal() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-l"), isTextInput: false),
        context: .terminalFocused
      ),
      .terminalPassthrough
    )
  }

  @Test
  func terminalInputSendKeyRemapsDispatchBeforePassthrough() throws {
    let router = try inputSendKeyRouter()

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-k"), isTextInput: false),
        context: .terminalFocused
      ),
      .dispatch(
        ActionRequest(id: "input.send_key", payload: ["key": .string("up")]),
        ActionContextSnapshot()
      )
    )
    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-j"), isTextInput: false),
        context: .terminalFocused
      ),
      .dispatch(
        ActionRequest(id: "input.send_key", payload: ["key": .string("down")]),
        ActionContextSnapshot()
      )
    )
  }

  @Test
  func sshPaneInheritsTerminalInputSendKeyRemaps() throws {
    expectEqual(
      try inputSendKeyRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-k"), isTextInput: false),
        context: .sshFocused
      ),
      .dispatch(
        ActionRequest(id: "input.send_key", payload: ["key": .string("up")]),
        ActionContextSnapshot()
      )
    )
  }

  @Test
  func terminalLeaderCanDispatchInputSendKeyRemap() throws {
    let router = try terminalInputSendKeyLeaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderTerminalFocused,
      session: &session
    )

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("k"), isTextInput: true),
        context: .leaderTerminalFocused,
        session: &session
      ),
      ShortcutRouteResult(
        decision: .dispatch(
          ActionRequest(id: "input.send_key", payload: ["key": .string("up")]),
          ActionContextSnapshot()
        ),
        effects: [.cancelLeaderTimeout],
        pendingState: nil
      )
    )
  }

  @Test
  func keyAfterCancelledPendingLeaderRoutesNormallyInCurrentContext() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()

    _ = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: .leaderWorkspace,
      session: &session
    )
    _ = router.cancelPendingLeader(because: .focusChanged, session: &session)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
        context: .leaderTerminalFocused,
        session: &session
      ).decision,
      .terminalPassthrough
    )
  }

  @Test
  func disabledTerminalBindingBlocksWorkspaceFallback() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .terminalPane,
        shortcut: Shortcut("cmd-p"),
        value: .disabled
      ),
      KeymapBinding(
        context: .workspace,
        shortcut: Shortcut("cmd-p"),
        value: .action("command_palette.open", payload: [:])
      ),
    ])
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: keymap,
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
        context: .terminalFocused
      ),
      .terminalPassthrough
    )
  }

  @Test
  func nativeInputKeepsTextEditingKeys() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("left"), isTextInput: false),
        context: .nativeInputFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func nativeInputKeepsModifiedTextNavigationShortcuts() throws {
    let shortcuts = [
      Shortcut("cmd-left"),
      Shortcut("cmd-right"),
      Shortcut("cmd-up"),
      Shortcut("cmd-down"),
      Shortcut("option-left"),
      Shortcut("option-right"),
      Shortcut("option-up"),
      Shortcut("option-down"),
      Shortcut("shift-left"),
      Shortcut("shift-right"),
      Shortcut("shift-up"),
      Shortcut("shift-down"),
      Shortcut("cmd-shift-left"),
      Shortcut("cmd-shift-right"),
      Shortcut("option-shift-left"),
      Shortcut("option-shift-right"),
    ]
    let keymap = IbudoKeymap(
      bindings: shortcuts.map { shortcut in
        KeymapBinding(
          context: .workspace,
          shortcut: shortcut,
          value: .action("command_palette.open", payload: [:])
        )
      })
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: keymap,
        registry: try ActionRegistry.builtIns()
      ).map)

    for shortcut in shortcuts {
      expectEqual(
        router.route(
          ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
          context: .nativeInputFocused
        ),
        .nativeInputPassthrough,
        shortcut.normalized
      )
    }
  }

  @Test
  func nativeInputKeepsDeletionShortcuts() throws {
    let shortcuts = [
      Shortcut("backspace"),
      Shortcut("delete"),
      Shortcut("shift-backspace"),
      Shortcut("shift-delete"),
      Shortcut("option-backspace"),
      Shortcut("option-delete"),
      Shortcut("option-shift-backspace"),
      Shortcut("option-shift-delete"),
      Shortcut("cmd-backspace"),
      Shortcut("cmd-delete"),
      Shortcut("cmd-shift-backspace"),
      Shortcut("cmd-shift-delete"),
    ]
    let keymap = IbudoKeymap(
      bindings: shortcuts.map { shortcut in
        KeymapBinding(
          context: .workspace,
          shortcut: shortcut,
          value: .action("command_palette.open", payload: [:])
        )
      })
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: keymap,
        registry: try ActionRegistry.builtIns()
      ).map)

    for shortcut in shortcuts {
      expectEqual(
        router.route(
          ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
          context: .nativeInputFocused
        ),
        .nativeInputPassthrough,
        shortcut.normalized
      )
    }
  }

  @Test
  func nativeInputKeepsPrintableTextInputShortcuts() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .workspace,
            shortcut: Shortcut("shift-a"),
            value: .action("command_palette.open", payload: [:])
          )
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("shift-a"), isTextInput: true),
        context: .nativeInputFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func nativeInputKeepsOptionTextInputShortcuts() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .workspace,
            shortcut: Shortcut("option-e"),
            value: .action("command_palette.open", payload: [:])
          )
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("option-e"), isTextInput: false),
        context: .nativeInputFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func nativeInputKeepsPrintableTextInputBeforeTerminalPassthrough() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("shift-a"),
            value: .action("terminal.clear", payload: [:])
          )
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("shift-a"), isTextInput: true),
        context: .nativeInputAndTerminalFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func nativeInputStillAllowsMappedNonNativeOwnedShortcutToDispatch() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
        context: .nativeInputFocused
      ),
      .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
    )
  }

  @Test
  func nativeInputDoesNotRouteSelectedTerminalPaneShortcut() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        context: .nativeInputFocusedWithSelectedTerminalPane
      ),
      .appKitPassthrough
    )
  }

  @Test
  func nativeInputDoesNotRouteSelectedFilePreviewPaneShortcut() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .filePreviewPane,
            shortcut: Shortcut("cmd-shift-c"),
            value: .action("file_preview.copy_path", payload: [:])
          )
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-c"), isTextInput: false),
        context: .nativeInputFocusedWithSelectedFilePreviewPane
      ),
      .appKitPassthrough
    )
  }

  @Test
  func focusedFilePreviewPaneRoutesFilePreviewPaneShortcut() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .filePreviewPane,
            shortcut: Shortcut("cmd-shift-c"),
            value: .action("file_preview.copy_path", payload: [:])
          )
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-c"), isTextInput: false),
        context: .filePreviewPaneFocused
      ),
      .dispatch(ActionRequest(id: "file_preview.copy_path"), ActionContextSnapshot())
    )
  }

  @Test
  func markedTextPreventsAccidentalAppRouting() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        context: .markedTextInTerminal
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func modalStateOutranksAppActionRouting() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut(ShortcutKeyName.escape), isTextInput: false),
        context: .modalOpen
      ),
      .handled(.modal)
    )
  }

  @Test
  func modalStatePassesTextInputThroughToNativeInput() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true),
        context: .modalNativeInputFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func modalStatePassesNonModalKeysThroughToAppKit() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("tab"), isTextInput: false),
        context: .modalOpen
      ),
      .appKitPassthrough
    )
  }

  @Test
  func paletteStatePassesNavigationToFocusedInput() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("down"), isTextInput: false),
        context: .paletteOpenInputFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func paletteStateConsumesOwnedKeysUntilInputIsFocused() throws {
    let shortcuts = [
      Shortcut("cmd-k"),
      Shortcut(ShortcutKeyName.returnKey),
      Shortcut(ShortcutKeyName.escape),
      Shortcut("up"),
      Shortcut("down"),
    ]

    for shortcut in shortcuts {
      expectEqual(
        try defaultRouter().route(
          ShortcutKeyEvent(shortcut: shortcut, isTextInput: false),
          context: .paletteOpen
        ),
        .handled(.commandPalette),
        shortcut.normalized
      )
    }
  }

  @Test
  func paletteStatePassesNonPaletteNativeKeysThroughWhenInputIsFocused() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-left"), isTextInput: false),
        context: .paletteOpenInputFocused
      ),
      .nativeInputPassthrough
    )
  }

  @Test
  func paletteStatePassesTextInputWhenInputIsNotYetFocused() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true),
        context: .paletteOpen
      ),
      .appKitPassthrough
    )
  }

  @Test
  func paletteStatePassesTextInputToFocusedInput() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true),
        context: .paletteOpenInputFocused
      ),
      .nativeInputPassthrough
    )
  }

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
        decision: .handled(.composer),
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

  private func defaultRouter() throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: .defaults,
        registry: try ActionRegistry.builtIns()
      ).map)
  }

  private func leaderRouter() throws -> ShortcutRouter {
    ShortcutRouter(map: try leaderMap())
  }

  private func inputSendKeyRouter() throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("ctrl-k"),
            value: .action("input.send_key", payload: ["key": .string("up")])
          ),
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("ctrl-j"),
            value: .action("input.send_key", payload: ["key": .string("down")])
          ),
        ]),
        registry: try ActionRegistry.builtIns()
      ).map
    )
  }

  private func terminalInputSendKeyLeaderRouter() throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .terminalPane,
              sequence: LeaderSequence(keys: ["k"]),
              value: .action("input.send_key", payload: ["key": .string("up")])
            ))
        ]),
        configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
        registry: try ActionRegistry.builtIns()
      ).map
    )
  }

  private func leaderRouterWithDisabledTerminalAndSshBindings() throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .terminalPane,
              sequence: LeaderSequence(keys: ["w"]),
              value: .disabled
            )),
          .leader(
            LeaderKeymapBinding(
              context: .sshPane,
              sequence: LeaderSequence(keys: ["w"]),
              value: .disabled
            )),
          .leader(
            LeaderKeymapBinding(
              context: .workspace,
              sequence: LeaderSequence(keys: ["w"]),
              value: .action("pane.focus_left", payload: [:])
            )),
        ]),
        configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
        registry: try ActionRegistry.builtIns()
      ).map
    )
  }

  private func leaderMap() throws -> EffectiveShortcutMap {
    EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w"]),
            value: .action("pane.focus_left", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w", "c"]),
            value: .action("pane.focus_right", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action("pane.focus_right", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["p", "c"]),
            value: .action("workspace_tab.create", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .sshPane,
            sequence: LeaderSequence(keys: ["s"]),
            value: .action("terminal.clear", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
      registry: try ActionRegistry.builtIns()
    ).map
  }
}

extension ShortcutRouteContext {
  fileprivate static let workspaceOnly = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let terminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let nativeInputFocused = ShortcutRouteContext(
    activeContexts: [.workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let nativeInputAndTerminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let nativeInputFocusedWithSelectedTerminalPane = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let nativeInputFocusedWithSelectedFilePreviewPane = ShortcutRouteContext(
    activeContexts: [.filePreviewPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let filePreviewPaneFocused = ShortcutRouteContext(
    activeContexts: [.filePreviewPane, .workspaceTab, .workspace],
    paneKeyboardFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let markedTextInTerminal = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    nativeTextInputFocused: true,
    firstResponderHasMarkedText: true,
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let modalOpen = ShortcutRouteContext(
    activeContexts: [.workspace],
    modalState: .active,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let modalNativeInputFocused = ShortcutRouteContext(
    activeContexts: [.workspace],
    modalState: .active,
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let paletteOpen = ShortcutRouteContext(
    activeContexts: [.commandPalette, .workspace],
    commandPaletteOpen: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let paletteOpenInputFocused = ShortcutRouteContext(
    activeContexts: [.commandPalette, .workspace],
    commandPaletteOpen: true,
    nativeTextInputFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let shortcutRecorderActive = ShortcutRouteContext(
    activeContexts: [.workspace],
    shortcutRecorderActive: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let composerFocused = ShortcutRouteContext(
    activeContexts: [.workspace],
    composerFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let leaderWorkspace = ShortcutRouteContext(
    activeContexts: [.workspace],
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let leaderTerminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let terminalWithoutLeaderBinding = ShortcutRouteContext(
    activeContexts: [.terminalPane],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )

  fileprivate static let sshFocused = ShortcutRouteContext(
    activeContexts: [.sshPane, .terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )
}
