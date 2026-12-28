import IbudoCommands
import IbudoCore
import Testing

@testable import IbudoStorage

struct ShortcutRouterSwiftPMTests {
  @Test
  func workspaceTabSendBindingDispatchesWithoutComposerFocus() throws {
    let keymap = IbudoKeymap(bindings: [KeymapBinding(
      context: .workspaceTab, shortcut: Shortcut("cmd-shift-return"),
      value: .action("composer.send", payload: [:]))])
    let built = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())
    #expect(built.diagnostics.isEmpty)
    let router = ShortcutRouter(map: built.map)
    #expect(router.route(
      ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-return"), isTextInput: false),
      context: .terminalFocused) == .dispatch(ActionRequest(id: "composer.send"), ActionContextSnapshot()))
  }

  @Test
  func composerCommandReturnDispatchesAndEscapeStaysNative() throws {
    let router = try defaultRouter()
    expectEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("cmd-return"), isTextInput: false),
        context: .composerFocused),
      .dispatch(ActionRequest(id: "composer.send"), ShortcutRouteContext.composerFocused.actionContext))
    expectEqual(
      router.route(ShortcutKeyEvent(shortcut: Shortcut("escape"), isTextInput: false),
        context: .composerFocused), .nativeInputPassthrough)
  }

  @Test
  func theComposerSendKeyCanBeMoved() throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(context: .composer, shortcut: Shortcut("cmd-return"), value: .disabled),
      KeymapBinding(
        context: .composer, shortcut: Shortcut("cmd-shift-return"),
        value: .action("composer.send", payload: [:])),
    ]).layered(over: .defaults)
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns()).map)
    func route(_ shortcut: String) -> ShortcutRouteDecision {
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
        context: .composerFocused)
    }

    #expect(route("cmd-return") == .appKitPassthrough)
    #expect(
      route("cmd-shift-return")
        == .dispatch(
          ActionRequest(id: "composer.send"), ShortcutRouteContext.composerFocused.actionContext))
  }

  @Test
  func composerCopyShortcutDispatchesOnlyInComposerAndPreservesNativeCopy() throws {
    let router = try defaultRouter()
    let context = ShortcutRouteContext(
      activeContexts: [.composer, .workspaceTab, .workspace],
      composerFocused: true, nativeTextInputFocused: true, actionContext: ActionContextSnapshot())
    let event = ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-c"), isTextInput: false)
    expectEqual(
      router.route(event, context: context),
      .dispatch(
        ActionRequest(id: "composer.copy"), context.actionContext))
    expectEqual(router.route(event, context: .workspaceOnly), .appKitPassthrough)
    expectEqual(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-c"), isTextInput: false), context: context),
      .nativeInputPassthrough)
  }

  @Test
  func composerMarkedTextKeepsReturnAndEscapeNative() throws {
    let router = try defaultRouter()
    let context = ShortcutRouteContext(
      activeContexts: [.composer], composerFocused: true, firstResponderHasMarkedText: true,
      actionContext: ActionContextSnapshot())
    for shortcut in ["cmd-return", "escape", "return", "shift-return", "alt-return"] {
      expectEqual(
        router.route(ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false), context: context),
        .nativeInputPassthrough)
    }
  }

  @Test
  func workspaceShortcutCanClaimFromTerminalFocus() throws {
    for (shortcut, actionID) in [
      ("cmd-k", "command_palette.open"), ("cmd-p", "palette.scope.files"),
    ] {
      let decision = try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
        context: .terminalFocused
      )

      expectEqual(
        decision,
        .dispatch(ActionRequest(id: ActionID(actionID)), ActionContextSnapshot())
      )
    }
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
  func browserDefaultsDispatchOnlyWithBrowserPaneKeyboardFocus() throws {
    let router = try defaultRouter()
    let expected: [(String, ActionID)] = [
      ("cmd-[", "browser.back"),
      ("cmd-]", "browser.forward"),
      ("cmd-r", "browser.reload"),
      ("cmd-l", "browser.focus_address_bar"),
    ]

    for (shortcut, actionID) in expected {
      expectEqual(
        router.route(
          ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
          context: .browserPaneFocused),
        .dispatch(
          ActionRequest(id: actionID), ShortcutRouteContext.browserPaneFocused.actionContext))
      expectEqual(
        router.route(
          ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
          context: .workspaceOnly),
        .appKitPassthrough)
    }
  }

  @Test
  func browserShortcutsDoNotReachASelectedButUnfocusedBrowserPane() throws {
    let router = try defaultRouter()
    let selectedBrowserPane = PaneActionContext(
      id: "browser-1", index: 0, kind: .browser, title: "Browser")
    let unfocused = ShortcutRouteContext(
      activeContexts: ActionContextDeriver.activeContexts(
        for: ActionContextSnapshot(
          workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
          selectedPane: selectedBrowserPane)),
      paneKeyboardFocused: false,
      actionContext: ActionContextSnapshot(selectedPane: selectedBrowserPane))

    expectTrue(unfocused.activeContexts.contains(.browserPane))
    for shortcut in ["cmd-[", "cmd-]", "cmd-r", "cmd-l"] {
      expectEqual(
        router.route(
          ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false), context: unfocused),
        .appKitPassthrough, shortcut)
    }
  }

  @Test
  func sSHPaneInheritsTerminalShortcutContext() throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("cmd-k"),
            value: .action("terminal.reload_config", payload: [:])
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
      .dispatch(ActionRequest(id: "terminal.reload_config"), ActionContextSnapshot())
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

  @Test(arguments: [
    [
      "cmd-left",
      "cmd-right",
      "cmd-up",
      "cmd-down",
      "option-left",
      "option-right",
      "option-up",
      "option-down",
      "shift-left",
      "shift-right",
      "shift-up",
      "shift-down",
      "cmd-shift-left",
      "cmd-shift-right",
      "option-shift-left",
      "option-shift-right",
    ],
    [
      "backspace",
      "delete",
      "shift-backspace",
      "shift-delete",
      "option-backspace",
      "option-delete",
      "option-shift-backspace",
      "option-shift-delete",
      "cmd-backspace",
      "cmd-delete",
      "cmd-shift-backspace",
      "cmd-shift-delete",
    ],
  ])
  func nativeInputKeepsTextNavigationAndDeletionShortcuts(chords: [String]) throws {
    let shortcuts = chords.map { Shortcut($0) }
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
            value: .action("terminal.reload_config", payload: [:])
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
        ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        context: .nativeInputFocused
      ),
      .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
    )
  }

  @Test
  func nativeInputDoesNotRouteSelectedTerminalPaneShortcut() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-d"), isTextInput: false),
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

  @Test(arguments: [
    ShortcutKeyEvent(shortcut: Shortcut("down"), isTextInput: false),
    ShortcutKeyEvent(shortcut: Shortcut("cmd-left"), isTextInput: false),
    ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true),
  ])
  func paletteStatePassesNavigationAndTextKeysToFocusedInput(event: ShortcutKeyEvent) throws {
    expectEqual(
      try defaultRouter().route(event, context: .paletteOpenInputFocused),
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

  @Test(arguments: ["tab", "shift-tab"])
  func paletteDeliversTabToFocusedInputAndTrapsItOtherwise(shortcut: String) throws {
    let event = ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false)
    expectEqual(
      try defaultRouter().route(event, context: .paletteOpenInputFocused),
      .nativeInputPassthrough
    )
    expectEqual(
      try defaultRouter().route(event, context: .paletteOpen),
      .handled(.commandPalette)
    )
  }

  @Test
  func paletteStateConsumesTextInputWhenInputIsNotYetFocused() throws {
    expectEqual(
      try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true),
        context: .paletteOpen
      ),
      .handled(.commandPalette)
    )
  }

  @Test
  func paletteDeliversCommandDigitsToFocusedInputInsteadOfSwitchingTabs() throws {
    let router = try defaultRouter()
    for digit in 1...9 {
      let event = ShortcutKeyEvent(shortcut: Shortcut("cmd-\(digit)"), isTextInput: false)
      expectEqual(
        router.route(event, context: .paletteOpenInputFocused), .nativeInputPassthrough, "cmd-\(digit)")
      expectEqual(
        router.route(event, context: .paletteOpen), .handled(.commandPalette), "cmd-\(digit)")
    }
  }

  @Test
  func commandDigitsStillSwitchTabsWhenPaletteIsClosed() throws {
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot())
    guard
      case .dispatch(let request, _) = try defaultRouter().route(
        ShortcutKeyEvent(shortcut: Shortcut("cmd-3"), isTextInput: false), context: context)
    else {
      Issue.record("cmd-3 did not dispatch")
      return
    }
    expectEqual(request, ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(3)]))
  }

  @Test
  func paletteBlocksBackgroundShortcutsAndPreservesSystemCommands() throws {
    let router = try defaultRouter()
    for context in [ShortcutRouteContext.paletteOpen, .paletteOpenInputFocused] {
      for shortcut in ["cmd-p", "cmd-,", "cmd-t", "cmd-w", "cmd-return",
        "cmd-r", "cmd-shift-p"] {
        expectEqual(router.route(ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
          context: context), .handled(.commandPalette), shortcut)
      }
      for shortcut in ["ctrl-a", "ctrl-e", "ctrl-1", "ctrl-,"] {
        expectEqual(router.route(ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
          context: context), context.nativeTextInputFocused ? .nativeInputPassthrough : .handled(.commandPalette), shortcut)
      }
      for shortcut in ["cmd-q", "cmd-h", "cmd-option-h", "cmd-m"] {
        expectEqual(router.route(ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
          context: context), .appKitPassthrough, shortcut)
      }
    }
  }

  func defaultRouter() throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: .defaults,
        registry: try ActionRegistry.builtIns()
      ).map)
  }

  func leaderRouter() throws -> ShortcutRouter {
    ShortcutRouter(map: try leaderMap())
  }

  func inputSendKeyRouter() throws -> ShortcutRouter {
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

  func terminalInputSendKeyLeaderRouter() throws -> ShortcutRouter {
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

  func leaderRouterWithDisabledTerminalAndSshBindings() throws -> ShortcutRouter {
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

  func leaderMap() throws -> EffectiveShortcutMap {
    EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .regular(
          KeymapBinding(
            context: .composer, shortcut: Shortcut("cmd-return"),
            value: .action("composer.send", payload: [:]))),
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
            value: .action("terminal.reload_config", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-.")),
      registry: try ActionRegistry.builtIns()
    ).map
  }
}

extension ShortcutRouteContext {
  fileprivate static let terminalFocused = ShortcutRouteContext(
    activeContexts: [.terminalPane, .workspaceTab, .workspace],
    terminalFocused: true,
    actionContext: ActionContextSnapshot()
  )
}
