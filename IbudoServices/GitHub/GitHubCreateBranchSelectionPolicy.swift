import IbudoCore

public enum GitHubCreateBranchSelectionPolicy {
  public static func choices(
    branches: [GitBranchEntry],
    remoteRepositories: [String: GitHubRepositoryID],
    baseRepositoryID: GitHubRepositoryID,
    defaultBaseRefName: String,
    currentLocalFullRef: String?
  ) -> GitHubCreateBranchChoices {
    let heads = branches.compactMap { branch -> GitHubCreateBranchChoice? in
      switch branch.kind {
      case .local:
        return choice(branch, repositoryID: nil)
      case .remoteTracking:
        guard let remoteName = branch.remoteName,
          let repositoryID = remoteRepositories[remoteName],
          repositoryID.host == baseRepositoryID.host
        else { return nil }
        return choice(branch, repositoryID: repositoryID)
      }
    }.sorted(by: branchOrder)

    var seenBaseRefs: Set<String> = []
    let bases = branches.compactMap { branch -> GitHubCreateBranchChoice? in
      guard branch.kind == .remoteTracking,
        let remoteName = branch.remoteName,
        remoteRepositories[remoteName] == baseRepositoryID,
        let value = choice(branch, repositoryID: baseRepositoryID),
        seenBaseRefs.insert(value.refName).inserted
      else { return nil }
      return value
    }.sorted(by: branchOrder)

    let selectedHead =
      currentLocalFullRef.flatMap { current in
        heads.first(where: { $0.fullRefName == current })?.fullRefName
      } ?? heads.first?.fullRefName
    let selectedBase = bases.first(where: { $0.refName == defaultBaseRefName })?.fullRefName

    return GitHubCreateBranchChoices(
      heads: heads, bases: bases,
      selectedHeadFullRef: selectedHead,
      selectedBaseFullRef: selectedBase)
  }

  private static func choice(
    _ branch: GitBranchEntry, repositoryID: GitHubRepositoryID?
  ) -> GitHubCreateBranchChoice? {
    let prefix: String
    switch branch.kind {
    case .local:
      prefix = "refs/heads/"
    case .remoteTracking:
      guard let remoteName = branch.remoteName else { return nil }
      prefix = "refs/remotes/\(remoteName)/"
    }
    guard branch.fullRefName.hasPrefix(prefix) else { return nil }
    let refName = String(branch.fullRefName.dropFirst(prefix.count))
    guard !refName.isEmpty else { return nil }
    return GitHubCreateBranchChoice(
      fullRefName: branch.fullRefName, refName: refName,
      displayName: branch.kind == .local ? refName : branch.remoteQualifiedDisplayName,
      kind: branch.kind, objectID: branch.objectID,
      remoteName: branch.remoteName, repositoryID: repositoryID,
      upstreamFullRefName: branch.upstreamFullRefName)
  }

  private static func branchOrder(
    _ lhs: GitHubCreateBranchChoice, _ rhs: GitHubCreateBranchChoice
  ) -> Bool {
    if lhs.kind != rhs.kind { return lhs.kind == .local }
    return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
  }
}
