import IbudoCore
import XCTest

@testable import IbudoCommands

final class ShortcutContextGraphTests: XCTestCase {
  func testWorkspaceOverlapsEveryContext() {
    for context in KeymapContext.allCases {
      XCTAssertTrue(ShortcutContextGraph.dayOne.overlaps(.workspace, context))
      XCTAssertTrue(ShortcutContextGraph.dayOne.overlaps(context, .workspace))
    }
  }

  func testTerminalPaneAndGitPanelDoNotOverlapDirectly() {
    XCTAssertFalse(ShortcutContextGraph.dayOne.overlaps(.terminalPane, .gitPanel))
    XCTAssertFalse(ShortcutContextGraph.dayOne.overlaps(.gitPanel, .terminalPane))
  }

  func testSameShortcutInNonOverlappingContextsIsValid() throws {
    let shortcut = Shortcut("cmd-k")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        binding(context: .terminalPane, shortcut: shortcut, actionID: "terminal.clear"),
        binding(context: .gitPanel, shortcut: shortcut, actionID: "git.refresh"),
      ]),
      registry: try registry("terminal.clear", "git.refresh")
    )

    XCTAssertEqual(result.diagnostics, [])
    XCTAssertEqual(result.conflictDiagnostics, [])
    XCTAssertEqual(result.map.binding(for: shortcut, in: .terminalPane)?.actionID, "terminal.clear")
    XCTAssertEqual(result.map.binding(for: shortcut, in: .gitPanel)?.actionID, "git.refresh")
  }

  func testSameShortcutInOverlappingContextsReportsConflictExactly() throws {
    let shortcut = Shortcut("cmd-k")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        binding(context: .workspace, shortcut: shortcut, actionID: "workspace.search"),
        binding(context: .terminalPane, shortcut: shortcut, actionID: "terminal.clear"),
      ]),
      registry: try registry("workspace.search", "terminal.clear")
    )

    XCTAssertEqual(result.diagnostics, [])
    XCTAssertEqual(
      result.conflictDiagnostics,
      [
        .conflict(
          shortcut: shortcut,
          leftContext: .workspace,
          rightContext: .terminalPane,
          leftActionID: "workspace.search",
          rightActionID: "terminal.clear"
        )
      ]
    )
    XCTAssertNil(result.map.binding(for: shortcut, in: .workspace))
    XCTAssertNil(result.map.binding(for: shortcut, in: .terminalPane))
    XCTAssertEqual(result.map, EffectiveShortcutMap())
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
