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
    for shortcut in ["cmd-t", "cmd-k", "ctrl-cmd-m"] {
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
}
