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
      // A local target may follow the focused pane to another folder of the same repository,
      // but not while it is retargeting to a folder that is still being resolved.
      source.cwd
        == (context.belongsToSourcePane || model.isRetargeting
          ? context.localCWD : model.target?.localCWD),
      executionRuntime?.matches(model, remote: source.remote) ?? (source.remote == nil),
      source.cwdSource.matchesGitDirectorySource(context.cwdSource),
      source.providerGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }
}
