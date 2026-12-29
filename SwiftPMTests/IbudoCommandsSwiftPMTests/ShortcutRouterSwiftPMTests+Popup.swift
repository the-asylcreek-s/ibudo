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
  func popupDoesNotStartTheLeader() throws {
    let router = try leaderRouter()
    var session = LeaderRoutingSession()
    let result = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-."), isTextInput: false),
      context: Self.popup, session: &session)

    #expect(result.decision == .terminalPassthrough)
    #expect(session.pendingState == nil)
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
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .workspace, shortcut: Shortcut("cmd-shift-u"),
        value: .action("popup.open", payload: [:]))
    ]).layered(over: .defaults)
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns()).map)

    #expect(
      route("cmd-w", with: router)
        == .dispatch(ActionRequest(id: "popup.put_back"), ActionContextSnapshot()))
    #expect(
      route("cmd-shift-u", with: router)
        == .dispatch(ActionRequest(id: "popup.open"), ActionContextSnapshot()))
  }
}
