import IbudoCore
import IbudoServices

extension GitFocusedRepoTarget {
  func hasSameRepositorySource(as other: GitFocusedRepoTarget) -> Bool {
    workspaceID == other.workspaceID && workspaceTabID == other.workspaceTabID
      && endpoint == other.endpoint && executionID == other.executionID
      && localCWD == other.localCWD
      && (endpoint == nil || endpoint == .local || sourcePaneContentID == other.sourcePaneContentID)
  }

  func hasSameRetargetIdentity(as other: GitFocusedRepoTarget) -> Bool {
    endpoint == other.endpoint
      && executionID == other.executionID
      && workspaceID == other.workspaceID
      && workspaceTabID == other.workspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && localCWD == other.localCWD
      && cwdSource == other.cwdSource
      && terminalProviderGeneration == other.terminalProviderGeneration
  }
}

extension GitFocusedRepoPathKind {
  init(_ pathKind: GitRepositoryResolvedPathKind) {
    switch pathKind {
    case .repositoryRoot:
      self = .repositoryRoot
    case .directory:
      self = .directory
    case .file:
      self = .file
    }
  }
}

extension GitFocusedRepoRuntimeModel {
  func stateUpdatingSourceDisplayMetadata(from target: GitFocusedRepoTarget) -> GitFocusedRepoState?
  {
    guard let context = state.resolvedContext,
      context.sourcePaneTitle != target.sourcePaneTitle
        || context.sourcePaneIndex != target.sourcePaneIndex
    else { return nil }
    let updated = GitFocusedRepoContext(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      sourcePaneTitle: target.sourcePaneTitle, sourcePaneIndex: target.sourcePaneIndex,
      localCWD: context.localCWD, cwdSource: context.cwdSource,
      terminalProviderGeneration: context.terminalProviderGeneration,
      repositoryID: context.repositoryID, repoRoot: context.repoRoot,
      pathKind: context.pathKind, snapshot: context.snapshot,
      resolvedAt: context.resolvedAt, requestID: context.requestID,
      contextGeneration: context.contextGeneration)
    if case .refreshFailed(_, let error) = state {
      return .refreshFailed(context: updated, error: error)
    }
    return .resolved(updated)
  }

  func selectRepository(_ repositoryID: GitRepositoryID) async {
    guard repositoryCandidates.contains(repositoryID), let discoveryContext,
      let executionRuntime, let context = state.resolvedContext, let target
    else { return }
    traceAction("git.repository.selected", actionID: "git.refresh", rowPath: nil)
    executionRuntime.select(repositoryID, in: discoveryContext, tabID: context.workspaceTabID)
    invalidateBranchActionContextEpoch()
    if await retargetAndResolve(target, selecting: repositoryID) {
      refreshFromUserAction()
    }
  }
}

extension GitFocusedRepoContext {
  func replacingSnapshot(_ snapshot: GitRepositorySnapshot?) -> GitFocusedRepoContext {
    GitFocusedRepoContext(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      sourcePaneContentID: sourcePaneContentID,
      sourcePaneTitle: sourcePaneTitle,
      sourcePaneIndex: sourcePaneIndex,
      localCWD: localCWD,
      cwdSource: cwdSource,
      terminalProviderGeneration: terminalProviderGeneration,
      repositoryID: repositoryID,
      repoRoot: repoRoot,
      pathKind: pathKind,
      snapshot: snapshot,
      resolvedAt: resolvedAt,
      requestID: requestID,
      contextGeneration: contextGeneration
    )
  }
}
