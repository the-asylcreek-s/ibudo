import Foundation

/// Indexes branch names without projecting actions for every branch.
public struct GitBranchPolicyIndex: Sendable {
  private struct Local: Sendable {
    let order: Int
    let branch: GitBranchEntry
  }

  private let localsByName: [String: Local]
  private let localsByRef: [String: GitBranchEntry]
  private let firstDescendant: [String: Local]
  private let remotesByLocalName: [String: [GitBranchEntry]]

  public init(branches: [GitBranchEntry]) throws {
    try self.init(branches: branches, checkCancellation: { try Task.checkCancellation() })
  }

  /// Pass a nonthrowing check for synchronous projections that must finish even in a cancelled task.
  public init(branches: [GitBranchEntry], checkCancellation: () throws -> Void) rethrows {
    var names: [String: Local] = [:]
    var refs: [String: GitBranchEntry] = [:]
    var descendants: [String: Local] = [:]
    var remotes: [String: [GitBranchEntry]] = [:]
    for (order, branch) in branches.enumerated() {
      try checkCancellation()
      guard branch.kind == .local else {
        remotes[branch.localName, default: []].append(branch)
        continue
      }
      let local = Local(order: order, branch: branch)
      let name = branch.localName
      if names[name] == nil { names[name] = local }
      if refs[branch.fullRefName] == nil { refs[branch.fullRefName] = branch }
      for separator in name.indices where name[separator] == "/" {
        try checkCancellation()
        let prefix = String(name[..<separator])
        if descendants[prefix] == nil { descendants[prefix] = local }
      }
    }
    try checkCancellation()
    localsByName = names
    localsByRef = refs
    firstDescendant = descendants
    remotesByLocalName = remotes
  }

  /// Folders in which local branches are checked out.
  public var worktreePaths: [String] {
    localsByRef.values.compactMap(\.checkedOutWorktreePath)
  }

  public func localBranch(fullRefName: String) -> GitBranchEntry? {
    localsByRef[fullRefName]
  }

  /// Remote-tracking branches whose name after the remote equals `localName`.
  public func remoteBranches(localName: String) -> [GitBranchEntry] {
    remotesByLocalName[localName] ?? []
  }

  public func derivedLocalState(for remote: GitBranchEntry) -> GitDerivedLocalBranchState {
    let name = remote.localName
    var collision = firstDescendant[name]
    for separator in name.indices where name[separator] == "/" {
      if let ancestor = localsByName[String(name[..<separator])],
        ancestor.order < (collision?.order ?? Int.max)
      {
        collision = ancestor
      }
    }
    // Hierarchical collisions precede exact matches, as in the shared branch policy.
    if let collision { return .conflicting(localFullRefName: collision.branch.fullRefName) }
    guard let local = localsByName[name]?.branch else { return .free }
    if GitBranchPolicy.directlyTracks(local, remote: remote) {
      return .sameUpstream(localFullRefName: local.fullRefName)
    }
    return .conflicting(localFullRefName: local.fullRefName)
  }
}
