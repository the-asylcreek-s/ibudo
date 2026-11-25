import IbudoCommands
import IbudoCore

extension GitFocusedRepoRuntimeStore {
  func actionContext(
    _ actionContext: ActionContextSnapshot,
    matches model: GitFocusedRepoRuntimeModel
  ) -> Bool {
    guard
      let repo = actionContext.repo,
      sourceActionContext(actionContext, matches: model),
      let context = model.state.resolvedContext,
      repo.repositoryID == context.repositoryID,
      repo.contextGeneration == context.contextGeneration
    else {
      return false
    }
    return true
  }

  func sourceActionContext(
    _ actionContext: ActionContextSnapshot,
    matches model: GitFocusedRepoRuntimeModel
  ) -> Bool {
    guard
      let context = model.state.resolvedContext,
      actionContext.workspace?.id == context.workspaceID,
      actionContext.workspaceTab?.id == context.workspaceTabID,
      let pane = actionContext.lastTerminalLikePane,
      pane.id == context.sourcePaneContentID,
      let resolved = pane.resolvedTerminalContext,
      resolved.workspaceID == context.workspaceID,
      resolved.workspaceTabID == context.workspaceTabID,
      resolved.paneContentID == context.sourcePaneContentID,
      (resolved.remoteCWD?.path ?? resolved.localCWD) == context.localCWD,
      executionRuntime?.matches(model, context: resolved) ?? (resolved.paneKind != .sshTerminal),
      resolved.cwdSource.matchesGitDirectorySource(context.cwdSource),
      resolved.resourceGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }
}
