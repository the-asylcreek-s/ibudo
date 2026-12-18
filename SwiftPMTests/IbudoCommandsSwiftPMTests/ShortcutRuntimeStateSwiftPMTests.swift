import IbudoCommands
import IbudoCore
import IbudoStorage
import Testing

@MainActor
struct ShortcutRuntimeStateSwiftPMTests {
  private let registry: ActionRegistry
  private let leader = ConfiguredLeaderShortcut(shortcut: Shortcut("space"), timeoutMilliseconds: 400)

  init() throws { registry = try ActionRegistry.builtIns() }

  private func keymap(binding shortcut: String) -> IbudoKeymap {
    IbudoKeymap(bindings: [
      KeymapBinding(
        context: .workspaceTab, shortcut: Shortcut(shortcut),
        value: .action("composer.send", payload: [:]))
    ])
  }

  private let context = ShortcutRouteContext(
    activeContexts: [.workspaceTab, .workspace], terminalFocused: true,
    actionContext: ActionContextSnapshot())

  private func decision(_ state: ShortcutRuntimeState, _ shortcut: String) -> ShortcutRouteDecision {
    state.router.route(
      ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: false), context: context)
  }

  @Test
  func rebuildReroutesARebinding() {
    let state = ShortcutRuntimeState(
      keymap: keymap(binding: "cmd-shift-return"), leader: leader, registry: registry)
    let send = ShortcutRouteDecision.dispatch(
      ActionRequest(id: "composer.send"), ActionContextSnapshot())
    #expect(decision(state, "cmd-shift-return") == send)

    #expect(state.rebuild(keymap: keymap(binding: "cmd-shift-j"), leader: leader, registry: registry))

    #expect(decision(state, "cmd-shift-j") == send)
    #expect(decision(state, "cmd-shift-return") != send)
    #expect(state.shortcutMap.binding(for: Shortcut("cmd-shift-j"), in: .workspaceTab) != nil)
  }

  @Test
  func rebuildChangesLeaderAndTimeout() {
    let state = ShortcutRuntimeState(keymap: .defaults, leader: leader, registry: registry)
    #expect(state.shortcutMap.configuredLeader == leader)

    let changed = ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-space"), timeoutMilliseconds: 900)
    #expect(state.rebuild(keymap: .defaults, leader: changed, registry: registry))

    #expect(state.shortcutMap.configuredLeader == changed)
    #expect(state.router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-space"), isTextInput: false),
      context: context) == .handled(.leader))
  }

  @Test
  func rebuildSkipsUnchangedInputs() {
    let state = ShortcutRuntimeState(keymap: .defaults, leader: leader, registry: registry)
    #expect(!state.rebuild(keymap: .defaults, leader: leader, registry: registry))
  }

  @Test
  func latestMapFollowsRebuild() {
    let state = ShortcutRuntimeState(
      keymap: keymap(binding: "cmd-shift-return"), leader: leader, registry: registry)
    _ = state.rebuild(keymap: keymap(binding: "cmd-shift-j"), leader: leader, registry: registry)
    let map = state.latestMap.withLock { $0 }
    #expect(map.binding(for: Shortcut("cmd-shift-j"), in: .workspaceTab) != nil)
  }
}
