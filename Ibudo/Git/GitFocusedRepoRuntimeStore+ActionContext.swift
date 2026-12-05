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
      let source = focusedSource(actionContext).source,
      source.paneID == context.sourcePaneContentID,
      source.cwd == context.localCWD,
      executionRuntime?.matches(model, remote: source.remote) ?? (source.remote == nil),
      source.cwdSource.matchesGitDirectorySource(context.cwdSource),
      source.providerGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }
}
