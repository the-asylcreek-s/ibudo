import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct BuiltInActionCatalogSwiftPMTests {
  @Test
  func builtInRegistryContainsCurrentDefaultKeymapActionIDs() throws {
    let registry = try ActionRegistry.builtIns()

    let registeredActionIDs = Set(registry.allDescriptors().map(\.id))
    let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))

    expectTrue(keymapActionIDs.isSubset(of: registeredActionIDs))
    expectTrue(registeredActionIDs.contains("diagnostics.copy_action_context"))
    expectTrue(registeredActionIDs.contains("workspace_tab.create"))
    expectTrue(registeredActionIDs.contains("workspace_tab.select"))
    expectTrue(registeredActionIDs.contains("workspace_tab.rename"))
    expectTrue(registeredActionIDs.contains("workspace_tab.close"))
  }

  @Test
  func paneActionsMutateSession() throws {
    let registry = try ActionRegistry.builtIns()

    expectTrue(
      try #require(registry.descriptor(for: "pane.split_right")).sideEffects.contains(
        .mutatesSession))
    expectTrue(
      try #require(registry.descriptor(for: "pane.split_down")).sideEffects.contains(
        .mutatesSession))
    expectTrue(
      try #require(registry.descriptor(for: "pane.close")).sideEffects.contains(.mutatesSession))
  }

  @Test
  func gitDiscardRequiresConfirmationAndMutatesExternalStateAndRecordsActivity() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "git.discard_selected"))

    expectTrue(descriptor.requiresConfirmation)
    expectTrue(descriptor.sideEffects.contains(.mutatesExternalState))
    expectTrue(descriptor.recordsActivity)
  }

  @Test
  func gitCommitIsUnavailableWithoutRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.commit"), context: ActionContextSnapshot())

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No Git repository is available for the focused context.",
          diagnosticCode: "missing_repo_context"
        ))
    )
  }

  @Test
  func gitCommitIsUnavailableWithoutStagedChanges() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: false)
    )

    let result = dispatcher.dispatch(ActionRequest(id: "git.commit"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No staged changes are available to commit.",
          diagnosticCode: "missing_staged_changes"
        ))
    )
  }

  @Test
  func gitCommitIsRuntimeUnavailableWithRepoAndStagedChanges() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: true)
    )

    let result = dispatcher.dispatch(ActionRequest(id: "git.commit"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
  }

  @Test
  func gitDiscardIsUnavailableWithoutRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")]),
      context: ActionContextSnapshot()
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No Git repository is available for the focused context.",
          diagnosticCode: "missing_repo_context"
        ))
    )
  }

  @Test
  func gitDiscardIsUnavailableWithoutSelectedTarget() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      activePanelMode: .git,
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasUnstagedChanges: true)
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.discard_selected", payload: ["target": .string("selection")]),
      context: context
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No Git change is selected.",
          diagnosticCode: "missing_git_selection"
        ))
    )
  }

  @Test
  func gitDiscardIsRuntimeUnavailableWhenRepoAndTargetExist() throws {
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

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
  }

  @Test
  func terminalClearRequiresFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "terminal.clear"), context: ActionContextSnapshot())

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No focused terminal pane is available.",
          diagnosticCode: "missing_terminal_pane"
        ))
    )
  }

  @Test
  func terminalClearIsRuntimeUnavailableWithFocusedTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  @Test
  func terminalClearIsRuntimeUnavailableWithFocusedSSHTerminalPane() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .sshTerminal, title: "SSH")
    )

    let result = dispatcher.dispatch(ActionRequest(id: "terminal.clear"), context: context)

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
    )
  }

  @Test
  func terminalReloadConfigIsRegisteredForPaletteWithoutDefaultKeymapBinding() throws {
    let registry = try ActionRegistry.builtIns()
    let descriptor = try #require(registry.descriptor(for: "terminal.reload_config"))

    expectEqual(descriptor.title, "Reload Terminal Config")
    expectEqual(descriptor.category, .terminal)
    expectEqual(descriptor.context, .workspace)
    expectTrue(descriptor.sideEffects.contains(.mutatesConfig))
    expectFalse(descriptor.requiresConfirmation)

    let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))
    expectFalse(keymapActionIDs.contains("terminal.reload_config"))
  }

  @Test
  func resetSessionRestoreRequiresDestructiveConfirmationAndMutatesSession() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "diagnostics.reset_session_restore"))

    expectEqual(descriptor.title, "Reset Session Restore")
    expectEqual(descriptor.category, .diagnostics)
    expectEqual(descriptor.context, .workspace)
    expectTrue(descriptor.sideEffects.contains(.mutatesSession))
    expectTrue(descriptor.requiresConfirmation)
    expectEqual(
      descriptor.confirmationPrompt,
      ActionConfirmationPrompt(
        id: "reset-session-restore",
        title: "Reset Session Restore",
        message: "Clear saved session restore state?",
        destructive: true
      )
    )
  }

  @Test
  func resetSessionRestoreHasNoDefaultKeymapBinding() throws {
    let keymapActionIDs = Set(IbudoKeymap.defaults.bindings.compactMap(\.value.actionID))

    expectFalse(keymapActionIDs.contains("diagnostics.reset_session_restore"))
  }

  @Test
  func resetSessionRestoreIsDispatchableByID() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers(
          resetSessionRestore: { request, _, confirmation in
            guard confirmation == .confirmed("reset-session-restore") else {
              return .failed(
                ActionDispatchFailure(
                  message: "Wrong confirmation.",
                  diagnostic: ActionDispatchDiagnostic(
                    actionID: request.id,
                    domain: .system,
                    severity: .error,
                    recovery: .needsUserAction,
                    message: "Wrong confirmation.",
                    diagnosticCode: "wrong_confirmation"
                  )
                ))
            }
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        )
      )
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed("reset-session-restore")
    )

    expectEqual(
      result,
      ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore")))
  }

  @Test
  func descriptorsDoNotExposeShortcutBindings() throws {
    let descriptor = try #require(
      try ActionRegistry.builtIns().descriptor(for: "command_palette.open"))
    let mirrorLabels = Set(Mirror(reflecting: descriptor).children.compactMap(\.label))

    expectFalse(mirrorLabels.contains("shortcut"))
    expectFalse(mirrorLabels.contains("defaultShortcut"))
    expectFalse(mirrorLabels.contains("keybinding"))
    expectFalse(mirrorLabels.contains("keyBinding"))
  }
}
