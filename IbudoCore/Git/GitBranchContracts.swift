import Foundation

public enum GitBranchKind: String, Sendable, Codable, Equatable, CaseIterable {
  case local
  case remoteTracking = "remote_tracking"
}

public struct GitBranchID: Sendable, Codable, Equatable, Hashable {
  public let fullRefName: String

  public init(fullRefName: String) {
    self.fullRefName = fullRefName
  }
}

/// How a local branch relates to its configured upstream, from Git's own `upstream:track`.
public enum GitBranchUpstreamTrack: Sendable, Codable, Equatable {
  case upToDate
  case ahead(Int)
  case behind(Int)
  case diverged(ahead: Int, behind: Int)
  /// The upstream is configured but its ref no longer exists.
  case gone
}

public struct GitBranchEntry: Sendable, Codable, Equatable {
  public let fullRefName: String
  public let displayName: String
  public let kind: GitBranchKind
  public let objectID: GitObjectID
  public let remoteName: String?
  public let upstreamFullRefName: String?
  public let upstreamDisplayName: String?
  /// Nil when the branch has no upstream.
  public let upstreamTrack: GitBranchUpstreamTrack?
  public let isCurrent: Bool
  public let checkedOutWorktreePath: String?
  /// True for the remote-tracking branch that `refs/remotes/<remote>/HEAD` points at.
  /// Read from the local ref, so it is as fresh as the last fetch.
  public private(set) var isRemoteDefault: Bool = false

  private enum CodingKeys: String, CodingKey {
    case fullRefName, displayName, kind, objectID, remoteName, upstreamFullRefName
    case upstreamDisplayName, upstreamTrack, isCurrent, checkedOutWorktreePath
  }

  public var id: GitBranchID {
    GitBranchID(fullRefName: fullRefName)
  }

  public var localName: String {
    switch kind {
    case .local:
      return String(fullRefName.dropFirst("refs/heads/".count))
    case .remoteTracking:
      guard let remoteName else {
        return displayName
      }
      return String(fullRefName.dropFirst("refs/remotes/\(remoteName)/".count))
    }
  }

  public var remoteQualifiedDisplayName: String {
    guard kind == .remoteTracking, let remoteName else {
      return displayName
    }
    let prefix = "\(remoteName)/"
    return displayName.hasPrefix(prefix) ? displayName : "\(prefix)\(displayName)"
  }

  public var searchText: String {
    [
      remoteQualifiedDisplayName,
      fullRefName,
      upstreamDisplayName,
      upstreamFullRefName,
    ].compactMap { $0 }.joined(separator: " ")
  }

  public init(
    fullRefName: String,
    displayName: String,
    kind: GitBranchKind,
    objectID: GitObjectID,
    remoteName: String? = nil,
    upstreamFullRefName: String? = nil,
    upstreamDisplayName: String? = nil,
    upstreamTrack: GitBranchUpstreamTrack? = nil,
    isCurrent: Bool = false,
    checkedOutWorktreePath: String? = nil,
    isRemoteDefault: Bool = false
  ) {
    self.fullRefName = fullRefName
    self.displayName = displayName
    self.kind = kind
    self.objectID = objectID
    self.remoteName = remoteName
    self.upstreamFullRefName = upstreamFullRefName
    self.upstreamDisplayName = upstreamDisplayName
    self.upstreamTrack = upstreamTrack
    self.isCurrent = isCurrent
    self.checkedOutWorktreePath = checkedOutWorktreePath
    self.isRemoteDefault = isRemoteDefault
  }
}

public enum GitDerivedLocalBranchState: Sendable, Equatable {
  case free
  case sameUpstream(localFullRefName: String)
  case conflicting(localFullRefName: String)
}

public enum GitExplicitBranchNameValidation: Sendable, Equatable {
  case valid(name: String)
  case empty
  case leadingWhitespace
  case trailingWhitespace
  case shorthand
  case invalidGitName
  case collision(fullRefName: String)
  case validationFailed
}

public enum GitBranchNameCheckResult: Sendable, Equatable {
  case accepted(emittedName: String)
  case rejected
  case failed
}

public enum GitBranchPolicy {
  public static func directlyTracks(_ local: GitBranchEntry, remote: GitBranchEntry) -> Bool {
    local.kind == .local
      && remote.kind == .remoteTracking
      && local.upstreamFullRefName == remote.fullRefName
  }

  public static func derivedLocalState(
    for remote: GitBranchEntry,
    among branches: [GitBranchEntry]
  ) -> GitDerivedLocalBranchState {
    if let hierarchyCollision = branches.first(where: {
      $0.kind == .local && namesCollideHierarchically($0.localName, remote.localName)
    }) {
      return .conflicting(localFullRefName: hierarchyCollision.fullRefName)
    }
    guard
      let local = branches.first(where: {
        $0.kind == .local && $0.localName == remote.localName
      })
    else {
      return .free
    }
    if directlyTracks(local, remote: remote) {
      return .sameUpstream(localFullRefName: local.fullRefName)
    }
    return .conflicting(localFullRefName: local.fullRefName)
  }

  private static func namesCollideHierarchically(_ lhs: String, _ rhs: String) -> Bool {
    lhs.hasPrefix("\(rhs)/") || rhs.hasPrefix("\(lhs)/")
  }

  public static func validateExplicitLocalName(
    _ name: String,
    authoritativeResult: GitBranchNameCheckResult,
    existingFullRefs: Set<String>
  ) -> GitExplicitBranchNameValidation {
    guard !name.isEmpty else {
      return .empty
    }
    guard
      name.unicodeScalars.first.map({ !CharacterSet.whitespacesAndNewlines.contains($0) })
        == true
    else {
      return .leadingWhitespace
    }
    guard
      name.unicodeScalars.last.map({ !CharacterSet.whitespacesAndNewlines.contains($0) })
        == true
    else {
      return .trailingWhitespace
    }
    switch authoritativeResult {
    case .accepted(let emittedName) where emittedName != name:
      return .shorthand
    case .accepted:
      break
    case .rejected:
      return .invalidGitName
    case .failed:
      return .validationFailed
    }
    let fullRefName = "refs/heads/\(name)"
    guard !existingFullRefs.contains(fullRefName) else {
      return .collision(fullRefName: fullRefName)
    }
    return .valid(name: name)
  }
}

public enum GitBranchActionID: String, Sendable, Equatable, Hashable, CaseIterable {
  case createBranch = "git.create_branch"
  case openRenameCurrentBranchModal = "git.open_rename_current_branch_modal"
  case renameCurrentBranch = "git.rename_current_branch"
  case openCheckoutRemoteBranchModal = "git.open_checkout_remote_branch_modal"
  case checkoutRemoteBranch = "git.checkout_remote_branch"
  case switchBranch = "git.switch_branch"
  case deleteBranch = "git.delete_branch"
  case fastForwardBranch = "git.fast_forward_branch"
  case setUpstream = "git.set_upstream"
  case unsetUpstream = "git.unset_upstream"
  case deleteRemoteBranch = "git.delete_remote_branch"
}

public struct GitCreateBranchTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let name: String

  public init(repositoryID: GitRepositoryID, name: String) {
    self.repositoryID = repositoryID
    self.name = name
  }
}

public struct GitLocalBranchTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String

  public init(repositoryID: GitRepositoryID, fullRefName: String) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
  }
}

public struct GitLocalBranchFastForwardTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String
  public let objectID: GitObjectID
  public let remoteName: String?
  public let remoteFullRefName: String?

  public init(
    repositoryID: GitRepositoryID, fullRefName: String, objectID: GitObjectID,
    remoteName: String? = nil, remoteFullRefName: String? = nil
  ) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
    self.objectID = objectID
    self.remoteName = remoteName
    self.remoteFullRefName = remoteFullRefName
  }
}

/// A remote-tracking branch to delete on its remote, bound to the oid the user saw.
public struct GitRemoteBranchDeleteTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String
  public let objectID: GitObjectID

  public init(repositoryID: GitRepositoryID, fullRefName: String, objectID: GitObjectID) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
    self.objectID = objectID
  }
}

public struct GitSetBranchUpstreamTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String
  public let upstreamFullRefName: String

  public init(repositoryID: GitRepositoryID, fullRefName: String, upstreamFullRefName: String) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
    self.upstreamFullRefName = upstreamFullRefName
  }
}

public struct GitRemoteBranchTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String
  public let proposedLocalName: String

  public init(repositoryID: GitRepositoryID, fullRefName: String, proposedLocalName: String) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
    self.proposedLocalName = proposedLocalName
  }
}

public struct GitRemoteBranchCheckoutTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let remoteFullRefName: String
  public let localName: String

  public init(repositoryID: GitRepositoryID, remoteFullRefName: String, localName: String) {
    self.repositoryID = repositoryID
    self.remoteFullRefName = remoteFullRefName
    self.localName = localName
  }
}

public struct GitCurrentBranchTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String

  public init(repositoryID: GitRepositoryID, fullRefName: String) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
  }
}

public struct GitRenameCurrentBranchTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let currentFullRefName: String
  public let newName: String

  public init(repositoryID: GitRepositoryID, currentFullRefName: String, newName: String) {
    self.repositoryID = repositoryID
    self.currentFullRefName = currentFullRefName
    self.newName = newName
  }
}

public struct GitLocalBranchDeleteTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let fullRefName: String
  public let objectID: GitObjectID

  public init(repositoryID: GitRepositoryID, fullRefName: String, objectID: GitObjectID) {
    self.repositoryID = repositoryID
    self.fullRefName = fullRefName
    self.objectID = objectID
  }
}

/// A folder in which the chosen branch is already checked out.
public struct GitWorktreeTarget: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let path: String

  public init(repositoryID: GitRepositoryID, path: String) {
    self.repositoryID = repositoryID
    self.path = path
  }
}

public enum GitBranchRowAvailability: Sendable, Equatable {
  case current
  case available
  case checkedOutInOtherWorktree(path: String)
  case unavailable
}

public enum GitBranchPrimaryAction: Sendable, Equatable {
  case unavailable
  case switchLocal(GitLocalBranchTarget)
  case checkoutRemote(GitRemoteBranchCheckoutTarget)
  case openWorktree(GitWorktreeTarget)

  public var actionID: GitBranchActionID? {
    switch self {
    case .unavailable, .openWorktree:
      nil
    case .switchLocal:
      .switchBranch
    case .checkoutRemote:
      .checkoutRemoteBranch
    }
  }
}

public enum GitBranchSecondaryAction: Sendable, Equatable {
  case openRenameCurrentBranchModal(GitCurrentBranchTarget)
  case openCheckoutRemoteBranchModal(GitRemoteBranchTarget)
  case deleteLocal(GitLocalBranchDeleteTarget)

  public var actionID: GitBranchActionID {
    switch self {
    case .openRenameCurrentBranchModal:
      .openRenameCurrentBranchModal
    case .openCheckoutRemoteBranchModal:
      .openCheckoutRemoteBranchModal
    case .deleteLocal:
      .deleteBranch
    }
  }
}

public struct GitBranchRowPolicy: Sendable, Equatable {
  public let availability: GitBranchRowAvailability
  public let primary: GitBranchPrimaryAction
  public let secondaries: [GitBranchSecondaryAction]

  public static func policy(
    for branch: GitBranchEntry,
    index: GitBranchPolicyIndex,
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID
  ) -> Self {
    switch branch.kind {
    case .local:
      localPolicy(for: branch, status: status, repositoryID: repositoryID)
    case .remoteTracking:
      remotePolicy(
        for: branch,
        derivedState: index.derivedLocalState(for: branch),
        localBranch: { index.localBranch(fullRefName: $0) },
        status: status,
        repositoryID: repositoryID
      )
    }
  }

  private static func localPolicy(
    for branch: GitBranchEntry,
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID
  ) -> Self {
    let isCurrent =
      !status.isDetached
      && status.currentName.map { "refs/heads/\($0)" } == branch.fullRefName
    let target = GitLocalBranchTarget(
      repositoryID: repositoryID,
      fullRefName: branch.fullRefName
    )
    if isCurrent {
      return Self(
        availability: .current,
        primary: .unavailable,
        secondaries: [
          .openRenameCurrentBranchModal(
            GitCurrentBranchTarget(
              repositoryID: repositoryID,
              fullRefName: branch.fullRefName
            )
          )
        ]
      )
    }
    if let path = branch.checkedOutWorktreePath {
      return Self(
        availability: .checkedOutInOtherWorktree(path: path),
        primary: .openWorktree(GitWorktreeTarget(repositoryID: repositoryID, path: path)),
        secondaries: []
      )
    }
    return Self(
      availability: .available,
      primary: .switchLocal(target),
      secondaries: [
        .deleteLocal(
          GitLocalBranchDeleteTarget(
            repositoryID: repositoryID,
            fullRefName: branch.fullRefName,
            objectID: branch.objectID
          )
        )
      ]
    )
  }

  private static func remotePolicy(
    for branch: GitBranchEntry,
    derivedState: GitDerivedLocalBranchState,
    localBranch: (String) -> GitBranchEntry?,
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID
  ) -> Self {
    let secondaries = [
      GitBranchSecondaryAction.openCheckoutRemoteBranchModal(
        GitRemoteBranchTarget(
          repositoryID: repositoryID,
          fullRefName: branch.fullRefName,
          proposedLocalName: branch.localName
        )
      )
    ]
    switch derivedState {
    case .free:
      return Self(
        availability: .available,
        primary: .checkoutRemote(
          GitRemoteBranchCheckoutTarget(
            repositoryID: repositoryID,
            remoteFullRefName: branch.fullRefName,
            localName: branch.localName
          )
        ),
        secondaries: secondaries
      )
    case .sameUpstream(let localFullRefName):
      guard
        let local = localBranch(localFullRefName)
      else {
        return Self(
          availability: .unavailable,
          primary: .unavailable,
          secondaries: secondaries
        )
      }
      let isCurrent =
        !status.isDetached
        && status.currentName.map { "refs/heads/\($0)" } == localFullRefName
      if isCurrent {
        return Self(
          availability: .available,
          primary: .unavailable,
          secondaries: secondaries
        )
      }
      if let path = local.checkedOutWorktreePath {
        return Self(
          availability: .checkedOutInOtherWorktree(path: path),
          primary: .openWorktree(GitWorktreeTarget(repositoryID: repositoryID, path: path)),
          secondaries: secondaries
        )
      }
      return Self(
        availability: .available,
        primary: .switchLocal(
          GitLocalBranchTarget(
            repositoryID: repositoryID,
            fullRefName: localFullRefName
          )
        ),
        secondaries: secondaries
      )
    case .conflicting:
      return Self(
        availability: .unavailable,
        primary: .unavailable,
        secondaries: secondaries
      )
    }
  }
}

extension GitRepositorySnapshot {
  private enum CodingKeys: String, CodingKey {
    case repositoryID
    case displayName
    case branch
    case branches
    case workingTree
    case recentHistory
    case stashes
    case availability
    case cacheFreshness
    case pendingOperations
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      repositoryID: try container.decode(GitRepositoryID.self, forKey: .repositoryID),
      displayName: try container.decode(String.self, forKey: .displayName),
      branch: try container.decode(GitBranchSnapshot.self, forKey: .branch),
      branches: try container.decodeIfPresent([GitBranchEntry].self, forKey: .branches) ?? [],
      workingTree: try container.decode(GitWorkingTreeSnapshot.self, forKey: .workingTree),
      recentHistory: try container.decode([GitHistoryEntry].self, forKey: .recentHistory),
      stashes: try container.decode([GitStashEntry].self, forKey: .stashes),
      availability: try container.decode(GitRepositoryAvailability.self, forKey: .availability),
      cacheFreshness: try container.decodeIfPresent(
        GitCacheFreshness.self, forKey: .cacheFreshness),
      pendingOperations: try container.decode(
        [GitPendingOperation].self, forKey: .pendingOperations)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(repositoryID, forKey: .repositoryID)
    try container.encode(displayName, forKey: .displayName)
    try container.encode(branch, forKey: .branch)
    try container.encode(branches, forKey: .branches)
    try container.encode(workingTree, forKey: .workingTree)
    try container.encode(recentHistory, forKey: .recentHistory)
    try container.encode(stashes, forKey: .stashes)
    try container.encode(availability, forKey: .availability)
    try container.encodeIfPresent(cacheFreshness, forKey: .cacheFreshness)
    try container.encode(pendingOperations, forKey: .pendingOperations)
  }
}
