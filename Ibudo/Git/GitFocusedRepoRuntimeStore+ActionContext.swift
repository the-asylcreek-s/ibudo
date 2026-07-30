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
      GitRepositoryPath.canonicalRoot(repo.root) == context.repoRoot,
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
      resolved.paneKind != .sshTerminal,
      resolved.remoteCWD == nil,
      resolved.localCWD == context.localCWD,
      resolved.cwdSource == context.cwdSource,
      resolved.providerGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }
}
