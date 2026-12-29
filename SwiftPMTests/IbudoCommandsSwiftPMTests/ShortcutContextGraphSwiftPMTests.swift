import IbudoCore
import Testing

@testable import IbudoCommands

struct ShortcutContextGraphSwiftPMTests {
  @Test
  func workspaceOverlapsEveryContextOfTheMainWindow() {
    for context in KeymapContext.allCases {
      let overlaps = context != .floatingPane && context != .popup
      expectEqual(ShortcutContextGraph.dayOne.overlaps(.workspace, context), overlaps)
      expectEqual(ShortcutContextGraph.dayOne.overlaps(context, .workspace), overlaps)
    }
  }

  @Test
  func terminalPaneAndGitPanelDoNotOverlapDirectly() {
    expectFalse(ShortcutContextGraph.dayOne.overlaps(.terminalPane, .gitPanel))
    expectFalse(ShortcutContextGraph.dayOne.overlaps(.gitPanel, .terminalPane))
  }

  @Test
  func sameShortcutInNonOverlappingContextsIsValid() throws {
    let shortcut = Shortcut("cmd-k")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        binding(context: .terminalPane, shortcut: shortcut, actionID: "terminal.reload_config"),
        binding(context: .gitPanel, shortcut: shortcut, actionID: "git.refresh"),
      ]),
      registry: try registry("terminal.reload_config", "git.refresh")
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    expectEqual(result.map.binding(for: shortcut, in: .terminalPane)?.actionID, "terminal.reload_config")
    expectEqual(result.map.binding(for: shortcut, in: .gitPanel)?.actionID, "git.refresh")
  }

  @Test
  func sameShortcutInOverlappingContextsReportsConflictExactly() throws {
    let shortcut = Shortcut("cmd-k")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        binding(context: .workspace, shortcut: shortcut, actionID: "workspace.search"),
        binding(context: .terminalPane, shortcut: shortcut, actionID: "terminal.reload_config"),
      ]),
      registry: try registry("workspace.search", "terminal.reload_config")
    )

    expectEqual(result.diagnostics, [])
    expectEqual(
      result.conflictDiagnostics,
      [
        .conflict(
          shortcut: shortcut,
          leftContext: .workspace,
          rightContext: .terminalPane,
          leftActionID: "workspace.search",
          rightActionID: "terminal.reload_config"
        )
      ]
    )
    expectNil(result.map.binding(for: shortcut, in: .workspace))
    expectNil(result.map.binding(for: shortcut, in: .terminalPane))
    expectEqual(result.map, EffectiveShortcutMap())
  }

  private func binding(
    context: KeymapContext,
    shortcut: Shortcut,
    actionID: ActionID
  ) -> KeymapBinding {
    KeymapBinding(context: context, shortcut: shortcut, value: .action(actionID, payload: [:]))
  }

  private func registry(_ actionIDs: ActionID...) throws -> ActionRegistry {
    try ActionRegistry(descriptors: actionIDs.map(descriptor))
  }

  private func descriptor(id: ActionID) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Action",
      category: .system,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}
