import Foundation
import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct DefaultPaneBindingsSwiftPMTests {
  private static let paneShortcuts: [(String, ActionID)] = [
    ("cmd-d", "pane.split_right"), ("cmd-shift-d", "pane.split_down"),
    ("cmd-option-left", "pane.focus_left"), ("cmd-option-right", "pane.focus_right"),
    ("cmd-option-up", "pane.focus_up"), ("cmd-option-down", "pane.focus_down"),
    ("ctrl-option-left", "pane.move_left"), ("ctrl-option-right", "pane.move_right"),
    ("ctrl-option-up", "pane.move_up"), ("ctrl-option-down", "pane.move_down"),
    ("cmd-option-return", "pane.toggle_maximize"), ("cmd-w", "pane.close"),
  ]

  private static func router(keymap: IbudoKeymap = .defaults) throws -> ShortcutRouter {
    ShortcutRouter(
      map: EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns()).map)
  }

  private static func routeContext(
    focused kind: PaneKind, paneKeyboardFocused: Bool = true, nativeTextInputFocused: Bool = false,
    composerFocused: Bool = false
  ) -> ShortcutRouteContext {
    let pane = PaneActionContext(id: "pane-1", index: 0, kind: kind, title: "Pane")
    let snapshot = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
      keyboardOwnerPane: pane, selectedPane: pane)
    return ShortcutRouteContext(
      activeContexts: ActionContextDeriver.activeContexts(for: snapshot),
      composerFocused: composerFocused, nativeTextInputFocused: nativeTextInputFocused,
      paneKeyboardFocused: paneKeyboardFocused, terminalFocused: kind.isTerminalLike,
      actionContext: snapshot)
  }

  private static func actionID(
    _ shortcut: String, router: ShortcutRouter, context: ShortcutRouteContext
  ) -> ActionID? {
    let decision = router.route(
      ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false), context: context)
    guard case .dispatch(let request, _) = decision else { return nil }
    return request.id
  }

  @Test
  func everyPaneKindResolvesTheDefaultPaneBindings() throws {
    let router = try Self.router()
    for kind in [PaneKind.terminal, .sshTerminal, .filePreview, .diff, .browser, .capturedPanel] {
      for (shortcut, action) in Self.paneShortcuts {
        expectEqual(
          Self.actionID(shortcut, router: router, context: Self.routeContext(focused: kind)),
          action, "\(shortcut) in \(kind)")
      }
    }
  }

  @Test
  func terminalOnlyBindingsStayInTerminalPanes() throws {
    let router = try Self.router()
    expectEqual(
      Self.actionID("cmd-k", router: router, context: Self.routeContext(focused: .terminal)),
      ActionID("terminal.clear"))
    expectEqual(
      Self.actionID("cmd-k", router: router, context: Self.routeContext(focused: .diff)), nil)
  }

  @Test
  func nativeTextInputsAndTheComposerKeepTheirKeys() throws {
    let router = try Self.router()
    for kind in [PaneKind.diff, .terminal, .browser] {
      let nativeInput = Self.routeContext(
        focused: kind, paneKeyboardFocused: false, nativeTextInputFocused: true)
      let composer = Self.routeContext(
        focused: kind, paneKeyboardFocused: false, composerFocused: true)
      for (shortcut, action) in Self.paneShortcuts where action != "pane.close" {
        expectEqual(
          Self.actionID(shortcut, router: router, context: nativeInput), nil,
          "\(shortcut) in a native text input over \(kind)")
        expectEqual(
          Self.actionID(shortcut, router: router, context: composer), nil,
          "\(shortcut) in the composer over \(kind)")
      }
    }
  }

  @Test
  func paneOwnedTextInputsBehaveLikeAFocusedPane() throws {
    // The browser address bar is pane-owned: no native-text-input flag, pane keyboard focus kept.
    let router = try Self.router()
    let addressBar = Self.routeContext(focused: .browser)
    expectEqual(
      Self.actionID("cmd-option-right", router: router, context: addressBar),
      ActionID("pane.focus_right"))
    expectEqual(
      Self.actionID("cmd-l", router: router, context: addressBar),
      ActionID("browser.focus_address_bar"))
  }

  @Test
  func theUsersWorkspaceTabBindingsShadowOnlyTheSameTriggers() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("pane-bindings-\(UUID().uuidString).jsonc")
    defer { try? FileManager.default.removeItem(at: url) }
    try """
    [{ "context": "WorkspaceTab", "bindings": {
      "cmd-w": "pane.close", "cmd-d": "pane.split_right", "cmd-shift-d": "pane.split_down",
      "cmd-opt-l": "pane.focus_right"
    } }]
    """.write(to: url, atomically: true, encoding: .utf8)
    let keymap = IbudoKeymapLoader().loadKeymap(from: url).keymap
    let built = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())
    let router = ShortcutRouter(map: built.map)
    let diff = Self.routeContext(focused: .diff)

    expectEqual(built.diagnostics, [])
    expectEqual(built.conflictDiagnostics, [])
    expectEqual(
      keymap.bindings.filter { $0.context == .pane }.map(\.shortcut.normalized).sorted(),
      Self.paneShortcuts.map(\.0).filter { !["cmd-d", "cmd-shift-d", "cmd-w"].contains($0) }
        .map { Shortcut($0).normalized }.sorted())
    expectEqual(Self.actionID("cmd-d", router: router, context: diff), ActionID("pane.split_right"))
    expectEqual(Self.actionID("cmd-opt-l", router: router, context: diff), ActionID("pane.focus_right"))
    expectEqual(
      Self.actionID("cmd-option-right", router: router, context: diff), ActionID("pane.focus_right"))
  }
}
