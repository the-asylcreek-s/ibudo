import IbudoCore
import IbudoServices

extension GitFocusedRepoTarget {
  func hasSameRepositorySource(as other: GitFocusedRepoTarget) -> Bool {
    workspaceID == other.workspaceID && workspaceTabID == other.workspaceTabID
      && endpoint == other.endpoint && executionID == other.executionID
      && localCWD == other.localCWD
      && (endpoint == nil || endpoint == .local || sourcePaneContentID == other.sourcePaneContentID)
  }

  /// A local folder is the same target whichever pane shows it; a remote one belongs to its pane.
  /// The same pane with a new provider generation is still a new target.
  func hasSameRetargetIdentity(as other: GitFocusedRepoTarget) -> Bool {
    let isLocal = endpoint == nil || endpoint == .local
    guard endpoint == other.endpoint, executionID == other.executionID,
      workspaceID == other.workspaceID, workspaceTabID == other.workspaceTabID,
      localCWD == other.localCWD
        || (isLocal
          && FileTreeRuntimeStore.canonicalFolderPath(localCWD)
            == FileTreeRuntimeStore.canonicalFolderPath(other.localCWD))
    else { return false }
    guard sourcePaneContentID == other.sourcePaneContentID else { return isLocal }
    return cwdSource.matchesGitDirectorySource(other.cwdSource)
      && terminalProviderGeneration == other.terminalProviderGeneration
  }
}

extension TerminalContextCWDSource {
  func matchesGitDirectorySource(_ other: Self) -> Bool {
    self == other
      || (self == .shellReported && other == .requested)
      || (self == .requested && other == .shellReported)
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
  /// Unavailable states that can resolve on their own: `git init`, or git installed later.
  var showsRecheckableUnavailable: Bool {
    guard case .unavailable(let unavailable) = state else { return false }
    return unavailable.reason == .notARepository || unavailable.reason == .gitUnavailable
  }

  /// A folder can become a repository without a cwd change (`git init` here or in a parent).
  func requestRepositoryRecheck() -> Bool {
    guard showsRecheckableUnavailable, let target, isRechecking(target) else { return false }
    // Clearing the target lets the next reconcile resolve the same folder again.
    self.target = nil
    return true
  }

  /// The repository on screen was deleted. Clearing the target lets the next reconcile resolve
  /// the folder again, which finds no repository (or the one around it).
  func requestResolveAfterRepositoryGone(_ repositoryID: GitRepositoryID) -> Bool {
    guard target != nil, state.resolvedContext?.repositoryID == repositoryID else { return false }
    target = nil
    return true
  }

  /// A recheck keeps showing the unavailable state instead of flashing "resolving".
  func isRechecking(_ target: GitFocusedRepoTarget) -> Bool {
    guard case .unavailable(let unavailable) = state else { return false }
    return unavailable.target?.hasSameRetargetIdentity(as: target) == true
  }

  func stateUpdatingSourceMetadata(from target: GitFocusedRepoTarget) -> GitFocusedRepoState?
  {
    guard let context = state.resolvedContext,
      context.sourcePaneContentID != target.sourcePaneContentID
        || context.sourcePaneTitle != target.sourcePaneTitle
        || context.sourcePaneIndex != target.sourcePaneIndex
        || context.cwdSource != target.cwdSource
        || context.terminalProviderGeneration != target.terminalProviderGeneration
    else { return nil }
    let updated = GitFocusedRepoContext(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: target.sourcePaneContentID,
      sourcePaneTitle: target.sourcePaneTitle, sourcePaneIndex: target.sourcePaneIndex,
      localCWD: context.localCWD, cwdSource: target.cwdSource,
      terminalProviderGeneration: target.terminalProviderGeneration,
      repositoryID: context.repositoryID, repoRoot: context.repoRoot,
      pathKind: context.pathKind, snapshot: context.snapshot,
      resolvedAt: context.resolvedAt, requestID: context.requestID,
      contextGeneration: context.contextGeneration, contentChanges: context.contentChanges)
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

  /// An SSH session can end before the pane stops reporting its folder.
  func keepsShownRepository(
    after result: GitRepositoryResolution, for target: GitFocusedRepoTarget
  ) -> Bool {
    guard result.error?.focusedRepoUnavailableReason == .remoteGitUnavailable,
      let shown = state.resolvedContext
    else { return false }
    return shown.sourcePaneContentID == target.sourcePaneContentID
      && shown.repositoryID.endpoint == target.endpoint && shown.localCWD == target.localCWD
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
      contextGeneration: contextGeneration,
      contentChanges: contentChanges
    )
  }
}
