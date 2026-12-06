import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

extension AppShellRestorer {
  /// Applies one server batch and refreshes only the tabs it changed. The caller keeps persistence
  /// captures suspended around it and handles the panes in `result.panes`, as for a whole install.
  static func applyBatch(
    _ batch: SessionRowBatch,
    applier: SessionBatchApplier,
    in workspaceStore: WorkspaceStore,
    projection: WorkspaceTabActionContextProjection,
    terminalRegistry: TerminalRuntimeRegistry,
    isGraphActive: Bool
  ) -> SessionBatchOutcome {
    let previousTabStores = Dictionary(uniqueKeysWithValues: workspaceStore.workspaces.flatMap {
      workspace in workspace.tabStore.tabs.map { ($0.id, workspace.tabStore) }
    })
    let before = workspaceStore.sessionPanes()
    let outcome = applier.apply(batch)
    guard case .applied(let result) = outcome else { return outcome }
    for pane in result.panes.removed where pane.content.kind.isTerminalLike {
      terminalRegistry.detachFromLayout(pane.content.id)
    }
    for pane in result.panes.inserted where pane.content.kind.isTerminalLike {
      // The server may still own the shell after an optimistic close retired its renderer.
      terminalRegistry.discardDestroyedEntry(pane.content.id)
    }
    refreshPaneTitlePresentation(before: before, after: workspaceStore.sessionPanes(), in: terminalRegistry)
    projection.refreshAfterLayoutInstall(
      in: workspaceStore, previousTabStores: previousTabStores, isGraphActive: isGraphActive,
      only: Set(result.changedTabs))
    return outcome
  }
}
