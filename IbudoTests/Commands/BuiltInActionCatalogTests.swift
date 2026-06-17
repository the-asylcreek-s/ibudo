import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoCommands

final class BuiltInActionCatalogTests: XCTestCase {
  func testBuiltInRegistryContainsCurrentDefaultKeymapActionIDs() throws {
    let registry = try ActionRegistry.builtIns()

    let registeredActionIDs = Set(registry.allDescriptors().map(\.id))
    let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))

    XCTAssertTrue(keymapActionIDs.isSubset(of: registeredActionIDs))
    XCTAssertTrue(registeredActionIDs.contains("diagnostics.copy_action_context"))
    XCTAssertTrue(registeredActionIDs.contains("workspace_tab.create"))
    XCTAssertTrue(registeredActionIDs.contains("workspace_tab.select"))
    XCTAssertTrue(registeredActionIDs.contains("workspace_tab.rename"))
    XCTAssertTrue(registeredActionIDs.contains("workspace_tab.close"))
  }

  func testPaneActionsMutateSession() throws {
    let registry = try ActionRegistry.builtIns()

    XCTAssertTrue(
      try XCTUnwrap(registry.descriptor(for: "pane.split_right")).sideEffects.contains(
        .mutatesSession))
    XCTAssertTrue(
      try XCTUnwrap(registry.descriptor(for: "pane.split_down")).sideEffects.contains(
        .mutatesSession))
    XCTAssertTrue(
      try XCTUnwrap(registry.descriptor(for: "pane.close")).sideEffects.contains(.mutatesSession))
  }

  func testGitDiscardRequiresConfirmationAndMutatesExternalStateAndRecordsActivity() throws {
    let descriptor = try XCTUnwrap(
      try ActionRegistry.builtIns().descriptor(for: "git.discard_selected"))

    XCTAssertTrue(descriptor.requiresConfirmation)
    XCTAssertTrue(descriptor.sideEffects.contains(.mutatesExternalState))
    XCTAssertTrue(descriptor.recordsActivity)
  }

  func testGitCommitIsUnavailableWithoutRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.commit"), context: ActionContextSnapshot())

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No Git repository is available for the focused context.",
          diagnosticCode: "missing_repo_context"
        ))
    )
  }

  func testGitCommitIsUnavailableWithoutStagedChanges() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: false)
    )

    let result = dispatcher.dispatch(ActionRequest(id: "git.commit"), context: context)

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No staged changes are available to commit.",
          diagnosticCode: "missing_staged_changes"
        ))
    )
  }

  func testGitCommitIsRuntimeUnavailableWithRepoAndStagedChanges() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: true)
    )

    let result = dispatcher.dispatch(ActionRequest(id: "git.commit"), context: context)

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
  }

  func testGitDiscardIsUnavailableWithoutRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")]),
      context: ActionContextSnapshot()
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No Git repository is available for the focused context.",
          diagnosticCode: "missing_repo_context"
        ))
    )
  }

  func testGitDiscardIsUnavailableWithoutSelectedTarget() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      activePanelMode: .git,
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasUnstagedChanges: true)
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")]),
      context: context
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No Git change is selected.",
          diagnosticCode: "missing_git_selection"
        ))
    )
  }

  func testGitDiscardIsRuntimeUnavailableWhenRepoAndTargetExist() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      activePanelMode: .git,
      repo: RepoActionContext(
        root: "/tmp/repo",
        branch: "main",
        hasUnstagedChanges: true,
        selectedTarget: "selection"
      )
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")]),
      context: context
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
  }

  func testTerminalClearRequiresFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "terminal.clear"), context: ActionContextSnapshot())

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No focused terminal pane is available.",
          diagnosticCode: "missing_terminal_pane"
        ))
    )
  }

  func testTerminalClearIsRuntimeUnavailableWithFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  func testTerminalClearIsRuntimeUnavailableWithFocusedSSHTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .sshTerminal, title: "SSH")
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  func testTerminalReloadConfigIsRegisteredForPaletteWithoutDefaultKeymapBinding() throws {
    let registry = try ActionRegistry.builtIns()
    let descriptor = try XCTUnwrap(registry.descriptor(for: "terminal.reload_config"))

    XCTAssertEqual(descriptor.title, "Reload Terminal Config")
    XCTAssertEqual(descriptor.category, .terminal)
    XCTAssertEqual(descriptor.context, .workspace)
    XCTAssertTrue(descriptor.sideEffects.contains(.mutatesConfig))
    XCTAssertFalse(descriptor.requiresConfirmation)

    let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))
    XCTAssertFalse(keymapActionIDs.contains("terminal.reload_config"))
  }

  func testDescriptorsDoNotExposeShortcutBindings() throws {
    let descriptor = try XCTUnwrap(
      try ActionRegistry.builtIns().descriptor(for: "command_palette.open"))
    let mirrorLabels = Set(Mirror(reflecting: descriptor).children.compactMap(\.label))

    XCTAssertFalse(mirrorLabels.contains("shortcut"))
    XCTAssertFalse(mirrorLabels.contains("defaultShortcut"))
    XCTAssertFalse(mirrorLabels.contains("keybinding"))
    XCTAssertFalse(mirrorLabels.contains("keyBinding"))
  }
}
