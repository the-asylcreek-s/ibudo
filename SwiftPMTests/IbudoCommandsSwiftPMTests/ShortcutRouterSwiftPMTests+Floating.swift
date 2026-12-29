import IbudoCommands
import IbudoCore
import Testing

@testable import IbudoStorage

extension ShortcutRouterSwiftPMTests {
  private static let floatingPane = ShortcutRouteContext(
    activeContexts: [], terminalFocused: true, floatingPaneFocused: true,
    actionContext: ActionContextSnapshot())

  @Test
  func floatingPaneKeysReachTheTerminalCloseThePaneOrAreConsumed() throws {
    let router = try defaultRouter()
    let route = { (shortcut: String) in
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
        context: Self.floatingPane)
    }
    for shortcut in ["a", "return", "escape", "tab", "ctrl-c", "cmd-c", "cmd-v", "cmd-="] {
      #expect(route(shortcut) == .terminalPassthrough, "\(shortcut)")
    }
    for shortcut in ["cmd-p", "cmd-k", "ctrl-cmd-m"] {
      #expect(route(shortcut) == .handled(.floatingPane), "\(shortcut)")
    }
    #expect(route("cmd-w") == .handled(.floatingPaneClose))
    for shortcut in ["cmd-q", "cmd-h", "cmd-m"] {
      #expect(route(shortcut) == .appKitPassthrough, "\(shortcut)")
    }
  }

  @Test(arguments: ["cmd-d", "ctrl-g"])
  func floatingPaneDockKeybindingRunsWithOrWithoutCommand(shortcut: String) throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .workspace, shortcut: Shortcut(shortcut),
            value: .action("terminal.dock_floating_pane", payload: [:]))
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    #expect(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
        context: Self.floatingPane)
        == .dispatch(
          ActionRequest(id: "terminal.dock_floating_pane"), Self.floatingPane.actionContext))
  }

  @Test(arguments: [
    ("terminal.new_pane", "terminal.dock_floating_pane_as_pane"),
    ("pane.split_right", "terminal.dock_floating_pane_right"),
    ("pane.split_down", "terminal.dock_floating_pane_down"),
    ("workspace_tab.create", "terminal.dock_floating_pane_as_tab"),
  ])
  func keysThatOpenAPaneAndDockKeysDockTheFloatingPaneInTheSamePlace(
    opening: ActionID, docking: ActionID
  ) throws {
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .workspace, shortcut: Shortcut("cmd-1"), value: .action(opening, payload: [:])),
          KeymapBinding(
            context: .workspace, shortcut: Shortcut("ctrl-2"), value: .action(docking, payload: [:])),
        ]),
        registry: try ActionRegistry.builtIns()
      ).map)

    for shortcut in ["cmd-1", "ctrl-2"] {
      #expect(
        router.route(
          ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false),
          context: Self.floatingPane)
          == .dispatch(ActionRequest(id: docking), Self.floatingPane.actionContext))
    }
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
