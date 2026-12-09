import Foundation

public struct GitRemoteSyncCachedAuthority: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let contextGeneration: Int
  public let localFullRef: GitFullRef?
  public let localObjectID: GitObjectID?
  public let configuredRemoteNames: [GitRemoteName]
  public let upstream: GitRemoteSyncUpstream?
  public let aheadCount: Int
  public let behindCount: Int

  public init(
    repositoryID: GitRepositoryID,
    contextGeneration: Int,
    localFullRef: GitFullRef?,
    localObjectID: GitObjectID?,
    configuredRemoteNames: [GitRemoteName],
    upstream: GitRemoteSyncUpstream?,
    aheadCount: Int,
    behindCount: Int
  ) {
    self.repositoryID = repositoryID
    self.contextGeneration = contextGeneration
    self.localFullRef = localFullRef
    self.localObjectID = localObjectID
    self.configuredRemoteNames = configuredRemoteNames
    self.upstream = upstream
    self.aheadCount = aheadCount
    self.behindCount = behindCount
  }
}

public enum GitRemoteSyncPolicyInput: Sendable, Equatable {
  case noRepository
  case remoteContext
  case localRepository(
    GitRemoteSyncCachedAuthority,
    isBusy: Bool,
    isAuthorityStale: Bool,
    unresolvedBlock: GitRemoteSyncUnresolvedBlock?
  )
}

public enum GitRemoteSyncUnavailableReason: String, Sendable, Codable, Equatable, Hashable {
  case noRepository = "no_repository"
  case remoteContext = "remote_context"
  case detachedHead = "detached_head"
  case noRemotes = "no_remotes"
  case noUpstream = "no_upstream"
  case upstreamAlreadyConfigured = "upstream_already_configured"
  case optionLikePullRemote = "option_like_pull_remote"
  case missingUpstreamTrackingRef = "missing_upstream_tracking_ref"
  case missingLocalObject = "missing_local_object"
  case busy
  case staleAuthority = "stale_authority"
  case unresolvedOutcome = "unresolved_outcome"
  case unresolvedRemoteNotConfigured = "unresolved_remote_not_configured"
}

public enum GitRemoteSyncAvailability: Sendable, Equatable {
  case available(GitRemoteSyncAction)
  case requiresRemoteSelection(GitRemoteSyncPickerAction, [GitRemoteName])
  case unavailable(GitRemoteSyncUnavailableReason)
}

public struct GitRemoteSyncActionAvailability: Sendable, Equatable {
  public let fetch: GitRemoteSyncAvailability
  public let pull: GitRemoteSyncAvailability
  public let push: GitRemoteSyncAvailability
  public let publish: GitRemoteSyncAvailability

  public init(
    fetch: GitRemoteSyncAvailability,
    pull: GitRemoteSyncAvailability,
    push: GitRemoteSyncAvailability,
    publish: GitRemoteSyncAvailability
  ) {
    self.fetch = fetch
    self.pull = pull
    self.push = push
    self.publish = publish
  }
}

public struct GitRemoteSyncLocalRefreshEffect: Sendable, Equatable {
  public let repositorySlices: Set<GitRepositoryRefreshSlice>
  public let invalidatesActiveWorkingTreeDiffs: Bool

  public init(
    repositorySlices: Set<GitRepositoryRefreshSlice>,
    invalidatesActiveWorkingTreeDiffs: Bool
  ) {
    self.repositorySlices = repositorySlices
    self.invalidatesActiveWorkingTreeDiffs = invalidatesActiveWorkingTreeDiffs
  }
}

public enum GitRemoteSyncGitHubRefreshEffect: String, Sendable, Equatable {
  case none
  case currentBranchPullRequest = "current_branch_pull_request"
  case currentBranchAndLists = "current_branch_and_lists"
}

public enum GitRemoteSyncRemoteOperandUse: String, Sendable, Equatable {
  case fetch
  case pull
  case push
  case publish
  case exactReadback = "exact_readback"
}

public enum GitRemoteSyncPolicy {
  public static func availability(
    for input: GitRemoteSyncPolicyInput
  ) -> GitRemoteSyncActionAvailability {
    switch input {
    case .noRepository:
      return unavailableForAll(.noRepository)
    case .remoteContext:
      return unavailableForAll(.remoteContext)
    case .localRepository(let authority, let isBusy, let isAuthorityStale, let block):
      if isBusy {
        return unavailableForAll(.busy)
      }
      if isAuthorityStale {
        return unavailableForAll(.staleAuthority)
      }
      return localAvailability(authority: authority, unresolvedBlock: block)
    }
  }

  public static func supportsEndOfOptionsRemote(
    _ action: GitRemoteSyncAction,
    remoteName: GitRemoteName
  ) -> Bool {
    switch action {
    case .pull, .pullMerge, .pullRebase:
      !remoteName.rawValue.hasPrefix("-")
    case .fetch, .fetchPrune, .fetchAll, .push, .publish, .deleteRemoteBranch:
      true
    }
  }

  public static func supportsEndOfOptionsRemote(
    _ use: GitRemoteSyncRemoteOperandUse,
    remoteName: GitRemoteName
  ) -> Bool {
    use != .pull || !remoteName.rawValue.hasPrefix("-")
  }

  public static func unresolvedBlock(
    afterAcceptedFetchOf remoteName: GitRemoteName,
    repositoryID: GitRepositoryID,
    currentBlock: GitRemoteSyncUnresolvedBlock?
  ) -> GitRemoteSyncUnresolvedBlock? {
    guard
      let currentBlock,
      currentBlock.repositoryID == repositoryID,
      currentBlock.remoteName == remoteName
    else {
      return currentBlock
    }
    return nil
  }

  public static func localRefreshEffect(
    afterStarting action: GitRemoteSyncAction
  ) -> GitRemoteSyncLocalRefreshEffect {
    switch action {
    case .fetch, .fetchPrune, .fetchAll, .push, .publish, .deleteRemoteBranch:
      GitRemoteSyncLocalRefreshEffect(
        repositorySlices: [.branch],
        invalidatesActiveWorkingTreeDiffs: false
      )
    case .pull, .pullMerge, .pullRebase:
      GitRemoteSyncLocalRefreshEffect(
        repositorySlices: [.branch, .workingTree, .history],
        invalidatesActiveWorkingTreeDiffs: true
      )
    }
  }

  public static func gitHubRefreshEffect(
    for action: GitRemoteSyncAction,
    outcome: GitRemoteSyncOutcome,
    localHeadChanged: Bool = false
  ) -> GitRemoteSyncGitHubRefreshEffect {
    guard outcome == .succeeded else {
      return .none
    }
    switch action {
    case .fetch, .fetchPrune, .fetchAll:
      return .currentBranchPullRequest
    case .pull, .pullMerge, .pullRebase:
      return localHeadChanged ? .currentBranchAndLists : .none
    case .push, .publish, .deleteRemoteBranch:
      return .currentBranchAndLists
    }
  }

  private static func localAvailability(
    authority: GitRemoteSyncCachedAuthority,
    unresolvedBlock: GitRemoteSyncUnresolvedBlock?
  ) -> GitRemoteSyncActionAvailability {
    if let upstream = authority.upstream,
      !authority.configuredRemoteNames.contains(upstream.remoteName)
    {
      return unavailableForAll(.staleAuthority)
    }
    let activeBlock =
      unresolvedBlock?.repositoryID == authority.repositoryID
      ? unresolvedBlock : nil
    let fetch: GitRemoteSyncAvailability
    if let activeBlock {
      fetch =
        authority.configuredRemoteNames.contains(activeBlock.remoteName)
        ? .available(.fetch(activeBlock.remoteName))
        : .unavailable(.unresolvedRemoteNotConfigured)
    } else {
      fetch = selectableAction(
        pickerAction: .fetch,
        remotes: authority.configuredRemoteNames,
        upstreamRemote: authority.upstream?.remoteName
      )
    }

    guard authority.localFullRef != nil else {
      return GitRemoteSyncActionAvailability(
        fetch: fetch,
        pull: .unavailable(.detachedHead),
        push: .unavailable(.detachedHead),
        publish: .unavailable(.detachedHead)
      )
    }

    let unresolved = activeBlock != nil
    guard let upstream = authority.upstream else {
      return GitRemoteSyncActionAvailability(
        fetch: fetch,
        pull: .unavailable(.noUpstream),
        push: .unavailable(unresolved ? .unresolvedOutcome : .noUpstream),
        publish: unresolved
          ? .unavailable(.unresolvedOutcome)
          : authority.localObjectID == nil
            ? .unavailable(.missingLocalObject)
            : selectableAction(
              pickerAction: .publish,
              remotes: authority.configuredRemoteNames,
              upstreamRemote: nil
            )
      )
    }

    let pull: GitRemoteSyncAvailability
    let push: GitRemoteSyncAvailability
    if !upstream.hasTrackingAuthority {
      pull = .unavailable(.missingUpstreamTrackingRef)
      push = .unavailable(.missingUpstreamTrackingRef)
    } else {
      pull =
        upstream.remoteName.rawValue.hasPrefix("-")
        ? .unavailable(.optionLikePullRemote) : .available(.pull)
      push =
        unresolved
        ? .unavailable(.unresolvedOutcome)
        : authority.localObjectID == nil
          ? .unavailable(.missingLocalObject) : .available(.push)
    }
    return GitRemoteSyncActionAvailability(
      fetch: fetch,
      pull: pull,
      push: push,
      publish: .unavailable(
        unresolved ? .unresolvedOutcome : .upstreamAlreadyConfigured
      )
    )
  }

  private static func selectableAction(
    pickerAction: GitRemoteSyncPickerAction,
    remotes: [GitRemoteName],
    upstreamRemote: GitRemoteName?
  ) -> GitRemoteSyncAvailability {
    if let upstreamRemote {
      return .available(.fetch(upstreamRemote))
    }
    switch remotes.count {
    case 0:
      return .unavailable(.noRemotes)
    case 1:
      switch pickerAction {
      case .fetch:
        return .available(.fetch(remotes[0]))
      case .publish:
        return .available(.publish(remotes[0]))
      }
    default:
      return .requiresRemoteSelection(pickerAction, remotes)
    }
  }

  private static func unavailableForAll(
    _ reason: GitRemoteSyncUnavailableReason
  ) -> GitRemoteSyncActionAvailability {
    GitRemoteSyncActionAvailability(
      fetch: .unavailable(reason),
      pull: .unavailable(reason),
      push: .unavailable(reason),
      publish: .unavailable(reason)
    )
  }
}
