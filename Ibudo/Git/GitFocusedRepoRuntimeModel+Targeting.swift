import IbudoCore
import IbudoServices

extension GitFocusedRepoTarget {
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
  func selectRepository(_ repositoryID: GitRepositoryID) async {
    guard repositoryCandidates.contains(repositoryID), let discoveryContext,
      let executionRuntime, let context = state.resolvedContext, let target else { return }
    traceAction("git.repository.selected", actionID: "git.refresh", rowPath: nil)
    executionRuntime.select(repositoryID, in: discoveryContext, tabID: context.workspaceTabID)
    invalidateBranchActionContextEpoch()
    if await retargetAndResolve(target, selecting: repositoryID) {
      refreshFromUserAction()
    }
  }
}
