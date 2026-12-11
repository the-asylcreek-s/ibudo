import Foundation

/// Extra ⌘K entries on a branch row in the palette, beyond the row's primary and secondary actions.
/// Whether each one can run now is decided by its action's availability, not here.
public enum GitBranchPaletteOption: Sendable, Equatable {
  case fastForward(GitLocalBranchTarget, upstream: String)
  /// Runs the plain Pull / Push of the current branch.
  case pullCurrent
  case pushCurrent
  case setUpstream(GitSetBranchUpstreamTarget, upstream: String)
  case unsetUpstream(GitLocalBranchTarget)
  /// A remote-tracking row becomes the upstream of the current branch.
  case setAsUpstreamOfCurrent(GitSetBranchUpstreamTarget, branchName: String)
  case deleteOnRemote(GitRemoteBranchDeleteTarget)

  public static func options(
    for branch: GitBranchEntry,
    index: GitBranchPolicyIndex,
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID
  ) -> [Self] {
    switch branch.kind {
    case .local:
      localOptions(for: branch, index: index, status: status, repositoryID: repositoryID)
    case .remoteTracking:
      remoteOptions(for: branch, index: index, status: status, repositoryID: repositoryID)
    }
  }

  private static func localOptions(
    for branch: GitBranchEntry,
    index: GitBranchPolicyIndex,
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID
  ) -> [Self] {
    let target = GitLocalBranchTarget(repositoryID: repositoryID, fullRefName: branch.fullRefName)
    let isCurrent = isCurrentBranch(branch, status: status)
    var options: [Self] = []
    if case .behind = branch.upstreamTrack, let upstream = branch.upstreamDisplayName,
      isCurrent || branch.checkedOutWorktreePath == nil
    {
      options.append(.fastForward(target, upstream: upstream))
    }
    if isCurrent { options += [.pullCurrent, .pushCurrent] }
    if branch.upstreamFullRefName == nil {
      options += index.remoteBranches(localName: branch.localName)
        .sorted { $0.fullRefName < $1.fullRefName }
        .map { remote in
          .setUpstream(
            GitSetBranchUpstreamTarget(
              repositoryID: repositoryID, fullRefName: branch.fullRefName,
              upstreamFullRefName: remote.fullRefName),
            upstream: remote.remoteQualifiedDisplayName)
        }
    } else {
      options.append(.unsetUpstream(target))
    }
    return options
  }

  private static func remoteOptions(
    for branch: GitBranchEntry,
    index: GitBranchPolicyIndex,
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID
  ) -> [Self] {
    var options: [Self] = []
    if !status.isDetached, let name = status.currentName,
      let current = index.localBranch(fullRefName: "refs/heads/\(name)"),
      current.upstreamFullRefName != branch.fullRefName
    {
      options.append(
        .setAsUpstreamOfCurrent(
          GitSetBranchUpstreamTarget(
            repositoryID: repositoryID, fullRefName: current.fullRefName,
            upstreamFullRefName: branch.fullRefName),
          branchName: name))
    }
    options.append(
      .deleteOnRemote(
        GitRemoteBranchDeleteTarget(
          repositoryID: repositoryID, fullRefName: branch.fullRefName, objectID: branch.objectID)))
    return options
  }

  private static func isCurrentBranch(_ branch: GitBranchEntry, status: GitBranchSnapshot) -> Bool {
    !status.isDetached && status.currentName.map { "refs/heads/\($0)" } == branch.fullRefName
  }
}
