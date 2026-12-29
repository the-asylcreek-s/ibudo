import IbudoCommands
import IbudoCore
import Testing

@testable import IbudoStorage

extension ShortcutRouterSwiftPMTests {
  private static let popup = ShortcutRouteContext(
    activeContexts: [], terminalFocused: true, popupFocused: true,
    actionContext: ActionContextSnapshot())

  private func route(_ shortcut: String, with router: ShortcutRouter) -> ShortcutRouteDecision {
    router.route(
      ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false), context: Self.popup)
  }

  @Test
  func popupKeysReachTheTerminalOrAreConsumedRatherThanActOnTheMainWindow() throws {
    let router = try defaultRouter()
    for shortcut in ["a", "return", "escape", "ctrl-c", "cmd-c", "cmd-v", "cmd-="] {
      #expect(route(shortcut, with: router) == .terminalPassthrough, "\(shortcut)")
    }
    for shortcut in ["cmd-t", "cmd-k", "cmd-0"] {
      #expect(route(shortcut, with: router) == .handled(.popup), "\(shortcut)")
    }
    for shortcut in ["cmd-q", "cmd-h", "cmd-m"] {
      #expect(route(shortcut, with: router) == .appKitPassthrough, "\(shortcut)")
    }
  }

  @Test
  func popupAndFloatingPaneDoNotStartTheLeader() throws {
    let router = try leaderRouter()
    let route = { (popupFocused: Bool, floatingPaneFocused: Bool) in
      var session = LeaderRoutingSession()
      let context = ShortcutRouteContext(
        activeContexts: [.terminalPane, .workspaceTab, .workspace], terminalFocused: true,
        popupFocused: popupFocused, floatingPaneFocused: floatingPaneFocused,
        actionContext: ActionContextSnapshot())
      return router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false), context: context,
        session: &session
      ).decision
    }
    #expect(route(false, false) == .handled(.leader))
    #expect(route(true, false) == .terminalPassthrough)
    #expect(route(false, true) == .terminalPassthrough)
  }

  @Test
  func popupMinimiseKeyWorksInThePopupAndTheMainWindow() throws {
    let router = try defaultRouter()
    let minimise = ShortcutRouteDecision.dispatch(
      ActionRequest(id: "popup.minimise"), ActionContextSnapshot())

    let mainWindow = ShortcutRouteContext(
      activeContexts: [.terminalPane, .workspaceTab, .workspace], terminalFocused: true,
      actionContext: ActionContextSnapshot())

    #expect(route("ctrl-cmd-m", with: router) == minimise)
    #expect(
      router.route(
        ShortcutKeyEvent(shortcut: Shortcut("ctrl-cmd-m"), isTextInput: false),
        context: mainWindow) == minimise)
  }

  @Test
  func popupClosePutsThePaneBackAndPopupBindingsDispatch() throws {
    let keymap = IbudoKeymap(bindingEntries: [
      .regular(
        KeymapBinding(
          context: .workspaceTab, shortcut: Shortcut("cmd-w"),
          value: .action("pane.close", payload: [:]))),
      .regular(
        KeymapBinding(
          context: .workspace, shortcut: Shortcut("cmd-shift-u"),
          value: .action("popup.open", payload: [:]))),
      .leader(
        LeaderKeymapBinding(
          context: .popup, sequence: LeaderSequence(keys: ["u"]),
          value: .action("popup.put_back", payload: [:]))),
    ]).layered(over: .defaults)
    let map = EffectiveShortcutMap.build(
      keymap: keymap, registry: try ActionRegistry.builtIns()
    ).map
    let router = ShortcutRouter(map: map)

    // The palette is in the main window, where ⌘W closes a pane. Leader keys never run in a popup.
    #expect(map.primaryBinding(for: ActionID("popup.put_back")) == nil)
    #expect(
      route("cmd-w", with: router)
        == .dispatch(ActionRequest(id: "popup.put_back"), ActionContextSnapshot()))
    #expect(
      route("cmd-shift-u", with: router)
        == .dispatch(ActionRequest(id: "popup.open"), ActionContextSnapshot()))
  }
}
