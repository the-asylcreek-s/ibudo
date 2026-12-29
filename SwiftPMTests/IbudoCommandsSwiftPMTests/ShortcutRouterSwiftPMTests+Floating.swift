import IbudoCommands
import IbudoCore
import Testing

@testable import IbudoStorage

extension ShortcutRouterSwiftPMTests {
  private static let floatingPane = ShortcutRouteContext(
    activeContexts: [], terminalFocused: true, floatingPaneFocused: true,
    actionContext: ActionContextSnapshot())

  private func dispatch(_ id: ActionID) -> ShortcutRouteDecision {
    .dispatch(ActionRequest(id: id), Self.floatingPane.actionContext)
  }

  private func floatingRoute(_ keymap: IbudoKeymap = .defaults) throws
    -> (String) -> ShortcutRouteDecision
  {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns()).map)
    return {
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut($0), isTextInput: false), context: Self.floatingPane)
    }
  }

  @Test
  func floatingPaneKeysReachTheTerminalActOnThePaneOrAreConsumed() throws {
    let route = try floatingRoute()
    for shortcut in ["a", "return", "escape", "tab", "ctrl-c", "cmd-c", "cmd-v", "cmd-="] {
      #expect(route(shortcut) == .terminalPassthrough, "\(shortcut)")
    }
    for shortcut in ["cmd-p", "cmd-k", "ctrl-cmd-m"] {
      #expect(route(shortcut) == .handled(.floatingPane), "\(shortcut)")
    }
    for (shortcut, action) in [
      ("cmd-shift-t", "terminal.dock_floating_pane_as_pane"),
      ("cmd-t", "terminal.dock_floating_pane_as_tab"),
      ("cmd-d", "terminal.dock_floating_pane_right"),
      ("cmd-shift-d", "terminal.dock_floating_pane_down"),
      ("cmd-w", "terminal.close_floating_pane"),
    ] {
      #expect(route(shortcut) == dispatch(ActionID(action)), "\(shortcut)")
    }
    for shortcut in ["cmd-q", "cmd-h", "cmd-m"] {
      #expect(route(shortcut) == .appKitPassthrough, "\(shortcut)")
    }
  }

  @Test(arguments: [KeymapContext.workspace, .workspaceTab, .pane])
  func theFloatingPanesKeysStayWhenTheMainWindowsChange(context: KeymapContext) throws {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: context, shortcut: Shortcut("cmd-d"),
        value: .action("pane.split_down", payload: [:])),
      KeymapBinding(
        context: context, shortcut: Shortcut("cmd-j"),
        value: .action("pane.split_right", payload: [:])),
      KeymapBinding(
        context: .terminalPane, shortcut: Shortcut("cmd-w"),
        value: .action("input.send_key", payload: ["key": .string("ctrl-w")])),
    ]).layered(over: .defaults)
    let route = try floatingRoute(keymap)

    #expect(route("cmd-d") == dispatch("terminal.dock_floating_pane_right"))
    #expect(route("cmd-j") == .handled(.floatingPane))
    #expect(route("cmd-w") == dispatch("terminal.close_floating_pane"))
  }

  @Test
  func aKeySwitchedOffInTheFloatingPaneDoesNotReachTheMainWindow() throws {
    let route = try floatingRoute(
      IbudoKeymap(bindings: [
        KeymapBinding(context: .floatingPane, shortcut: Shortcut("cmd-d"), value: .disabled),
        KeymapBinding(
          context: .floatingPane, shortcut: Shortcut("cmd-e"),
          value: .action("command_palette.open", payload: [:])),
      ]).layered(over: .defaults))

    #expect(route("cmd-d") == .handled(.floatingPane))
    #expect(route("cmd-e") == .handled(.floatingPane))
  }

  @Test(arguments: [KeymapContext.workspace, .floatingPane], ["cmd-g", "ctrl-g"])
  func aDockKeybindingRunsWithOrWithoutCommand(context: KeymapContext, shortcut: String) throws {
    let route = try floatingRoute(
      IbudoKeymap(bindings: [
        KeymapBinding(
          context: context, shortcut: Shortcut(shortcut),
          value: .action("terminal.dock_floating_pane", payload: [:]))
      ]))

    #expect(route(shortcut) == dispatch("terminal.dock_floating_pane"))
  }

  @Test(arguments: ["cmd-k", "ctrl-g"])
  func aKeyMappedToAnotherKeyIsSentAsMappedForTheKindOfPaneInTheWindow(shortcut: String) throws {
    let send = { (key: String) in
      ActionRequest(id: "input.send_key", payload: ["key": .string(key)])
    }
    let binding = { (context: KeymapContext, key: String) in
      KeymapBinding(
        context: context, shortcut: Shortcut(shortcut),
        value: .action("input.send_key", payload: send(key).payload))
    }
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          binding(.terminalPane, "alt-z"), binding(.sshPane, "alt-x"),
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)
    for (popupFocused, isSSH) in [(false, false), (false, true), (true, false), (true, true)] {
      let context = ShortcutRouteContext(
        activeContexts: [], terminalFocused: true, popupFocused: popupFocused,
        floatingPaneFocused: !popupFocused, paneWindowHoldsSSH: isSSH,
        actionContext: ActionContextSnapshot())
      #expect(
        router.route(
          ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false), context: context)
          == .dispatch(send(isSSH ? "alt-x" : "alt-z"), context.actionContext))
    }
  }
}
