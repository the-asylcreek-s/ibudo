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

  private func defaultRouter() throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: .defaults,
        registry: try ActionRegistry.builtIns()
      ).map)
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
}
