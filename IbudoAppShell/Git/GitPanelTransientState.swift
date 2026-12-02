import Foundation
import IbudoCommands
import IbudoCore

extension GitFocusedRepoPanelState {
  public init(state: GitFocusedRepoState) {
    switch state {
    case .unavailable(let unavailable):
      self = .unavailable(unavailable)
    case .resolving(let target, _):
      self = .resolving(target: target)
    case .resolved(let context):
      self = .resolved(context)
    case .refreshFailed(let context, _):
      self = .refreshFailed(context: context, reason: .refreshFailed)
    }
  }
}

public enum GitPanelPendingRowOperation: String, Sendable, Equatable {
  case stage
  case unstage
}

public enum GitPanelTab: String, CaseIterable, Identifiable, Sendable, Equatable {
  case changes = "Changes"
  case history = "History, Stash, PR"

  public var id: String { rawValue }
}

public enum GitPanelRefreshPhase: String, Sendable, Equatable {
  case idle
  case loading
  case revalidating
  case failed
}

public enum GitPanelInteraction: Sendable, Equatable {
  case selectRepository(GitRepositoryID, context: ActionContextSnapshot)
  case selectTab(GitPanelTab)
  case selectPath(String?)
  case setExpandedNodeIDs(Set<String>)
  case toggleExpandedNodeID(String, defaultNodeIDs: Set<String>)
  case setScrollAnchor(String?)
  case selectPullRequestFilter(GitHubPullRequestFilter)
  case selectDiffScope(CapturedDiffSource)
}

public struct GitPanelInlineFailure: Sendable, Equatable {
  public let actionID: ActionID
  public let message: String
  public let recovery: String

  public init(actionID: ActionID, message: String, recovery: String) {
    self.actionID = actionID
    self.message = message
    self.recovery = recovery
  }
}

public struct GitPanelRemoteSyncProjection: Sendable, Equatable {
  public let contextGeneration: Int
  public let projection: GitRemoteSyncProjection

  public init(contextGeneration: Int, projection: GitRemoteSyncProjection) {
    self.contextGeneration = contextGeneration
    self.projection = projection
  }
}

public struct GitPanelTransientState: Sendable, Equatable {
  public let repositoryStatuses: [GitRepositoryID: GitPanelRepositoryStatus]
  public let repositoryCandidates: [GitRepositoryID]
  public let repositoryDiscoveryPath: String?
  public let commitDraft: String
  public let pendingRowOperations: [String: GitPanelPendingRowOperation]
  public let isBulkOperationPending: Bool
  public let inlineFailure: GitPanelInlineFailure?
  public let stashInlineNotification: GitPanelInlineFailure?
  public let ownerRepositoryKey: GitRepositoryKey?
  public let repositoryKey: String?
  public let stashPickerOwnerID: String?
  public let selectedTab: GitPanelTab
  public let selectedPath: String?
  public let expandedNodeIDs: Set<String>?
  public let scrollAnchor: String?
  public let isRetargeting: Bool
  public let workingTreeRefreshPhase: GitPanelRefreshPhase
  public let historyRefreshPhase: GitPanelRefreshPhase
  public let stashRefreshPhase: GitPanelRefreshPhase
  public let branchRefreshPhase: GitPanelRefreshPhase
  public let latestCommitTargetID: String?
  public let historyTargetIDs: [String]
  public let stashTargetIDs: [String]
  public let stashCreateTargetAvailability: [GitStashCreateTarget: GitStashCreateTargetAvailability]
  public let isStashOperationPending: Bool
  public let isBranchMutationPending: Bool
  public let branchInlineNotification: GitPanelInlineFailure?
  public let pullRequestsProjection: GitPanelPullRequestsProjection?
  public let remoteSyncProjection: GitPanelRemoteSyncProjection?
  public let remoteSyncAvailability: GitRemoteSyncActionAvailability?
  public let remoteSyncHasTrackingAuthority: Bool?
  /// The Changes tab's scope; not persisted, and Uncommitted after a repository change.
  public let diffScope: CapturedDiffSource
  public let diffScopeHistory: GitDiffScopeHistory

  public init(
    repositoryCandidates: [GitRepositoryID] = [],
    repositoryDiscoveryPath: String? = nil,
    repositoryStatuses: [GitRepositoryID: GitPanelRepositoryStatus] = [:],
    commitDraft: String = "",
    pendingRowOperations: [String: GitPanelPendingRowOperation] = [:],
    isBulkOperationPending: Bool = false,
    inlineFailure: GitPanelInlineFailure? = nil,
    stashInlineNotification: GitPanelInlineFailure? = nil,
    ownerRepositoryKey: GitRepositoryKey? = nil,
    repositoryKey: String? = nil,
    stashPickerOwnerID: String? = nil,
    selectedTab: GitPanelTab = .changes,
    selectedPath: String? = nil,
    expandedNodeIDs: Set<String>? = nil,
    scrollAnchor: String? = nil,
    isRetargeting: Bool = false,
    workingTreeRefreshPhase: GitPanelRefreshPhase = .idle,
    historyRefreshPhase: GitPanelRefreshPhase = .idle,
    stashRefreshPhase: GitPanelRefreshPhase = .idle,
    branchRefreshPhase: GitPanelRefreshPhase = .idle,
    latestCommitTargetID: String? = nil,
    historyTargetIDs: [String] = [],
    stashTargetIDs: [String] = [],
    stashCreateTargetAvailability:
      [GitStashCreateTarget: GitStashCreateTargetAvailability] = [:],
    isStashOperationPending: Bool = false,
    isBranchMutationPending: Bool = false,
    branchInlineNotification: GitPanelInlineFailure? = nil,
    pullRequestsProjection: GitPanelPullRequestsProjection? = nil,
    remoteSyncProjection: GitPanelRemoteSyncProjection? = nil,
    remoteSyncAvailability: GitRemoteSyncActionAvailability? = nil,
    remoteSyncHasTrackingAuthority: Bool? = nil,
    diffScope: CapturedDiffSource = .uncommitted,
    diffScopeHistory: GitDiffScopeHistory = .loading
  ) {
    self.repositoryCandidates = repositoryCandidates
    self.repositoryDiscoveryPath = repositoryDiscoveryPath
    self.repositoryStatuses = repositoryStatuses
    self.commitDraft = commitDraft
    self.pendingRowOperations = pendingRowOperations
    self.isBulkOperationPending = isBulkOperationPending
    self.inlineFailure = inlineFailure
    self.stashInlineNotification = stashInlineNotification
    self.ownerRepositoryKey = ownerRepositoryKey
    self.repositoryKey = repositoryKey
    self.stashPickerOwnerID = stashPickerOwnerID
    self.selectedTab = selectedTab
    self.selectedPath = selectedPath
    self.expandedNodeIDs = expandedNodeIDs
    self.scrollAnchor = scrollAnchor
    self.isRetargeting = isRetargeting
    self.workingTreeRefreshPhase = workingTreeRefreshPhase
    self.historyRefreshPhase = historyRefreshPhase
    self.stashRefreshPhase = stashRefreshPhase
    self.branchRefreshPhase = branchRefreshPhase
    self.latestCommitTargetID = latestCommitTargetID
    self.historyTargetIDs = historyTargetIDs
    self.stashTargetIDs = stashTargetIDs
    self.stashCreateTargetAvailability = stashCreateTargetAvailability
    self.isStashOperationPending = isStashOperationPending
    self.isBranchMutationPending = isBranchMutationPending
    self.branchInlineNotification = branchInlineNotification
    self.pullRequestsProjection = pullRequestsProjection
    self.remoteSyncProjection = remoteSyncProjection
    self.remoteSyncAvailability = remoteSyncAvailability
    self.remoteSyncHasTrackingAuthority = remoteSyncHasTrackingAuthority
    self.diffScope = diffScope
    self.diffScopeHistory = diffScopeHistory
  }
}

extension GitPanelModel {
  var isWorkingTreeRefreshing: Bool {
    workingTreeRefreshPhase == .loading || workingTreeRefreshPhase == .revalidating
  }

  var workingTreeRefreshMessage: String? {
    switch workingTreeRefreshPhase {
    case .loading:
      hasRepositorySnapshot && sections.isEmpty ? "Loading changes…" : nil
    case .revalidating:
      nil
    case .failed:
      hasRepositorySnapshot
        ? "Changes refresh failed. Showing cached data."
        : "Changes unavailable."
    case .idle:
      nil
    }
  }

  var historyRefreshMessage: String? {
    switch historyRefreshPhase {
    case .loading:
      "Loading history…"
    case .revalidating:
      "Refreshing history…"
    case .failed:
      historyRows.isEmpty
        ? "History unavailable." : "History refresh failed. Showing cached data."
    case .idle:
      nil
    }
  }

  var stashRefreshMessage: String? {
    switch stashRefreshPhase {
    case .loading:
      "Loading stashes…"
    case .revalidating:
      "Refreshing stashes…"
    case .failed:
      stashRows.isEmpty ? "Stashes unavailable." : "Stash refresh failed. Showing cached data."
    case .idle:
      nil
    }
  }

}
