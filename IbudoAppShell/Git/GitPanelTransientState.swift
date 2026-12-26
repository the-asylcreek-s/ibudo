import Foundation
import IbudoCommands
import IbudoCore

extension GitFocusedRepoPanelState {
  public static let remoteSessionLostDetail =
    "Can't reach this repository's Git session. Reconnect and try again."

  public init(state: GitFocusedRepoState) {
    switch state {
    case .unavailable(let unavailable):
      self = .unavailable(unavailable)
    case .resolving(let target, _):
      self = .resolving(target: target)
    case .resolved(let context):
      self = .resolved(context)
    case .refreshFailed(let context, let error):
      self = .refreshFailed(
        context: context,
        reason: error.code == .remoteGitUnavailable ? .remoteGitUnavailable : .refreshFailed)
    }
  }

  /// The repository the diff list shows, which stays while its SSH connection is down.
  var diffContext: GitFocusedRepoContext? {
    switch self {
    case .resolved(let context), .refreshFailed(let context, .remoteGitUnavailable): context
    case .resolving, .refreshFailed, .unavailable: nil
    }
  }
}

public enum GitPanelPendingRowOperation: String, Sendable, Equatable {
  case stage
  case unstage
}

public enum GitPanelTab: String, CaseIterable, Identifiable, Sendable, Equatable {
  case diff = "Diff"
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

/// Reads the live commit draft inside `GitPanelCommitBox` so typing only invalidates the commit box,
/// not the enclosing `GitPanelModel` or diff tree.
public struct GitCommitDraftProvider: Sendable, Equatable {
  private let identity: ObjectIdentifier
  private let read: @MainActor @Sendable () -> String

  public init<Owner: AnyObject>(owner: Owner, read: @escaping @MainActor @Sendable () -> String) {
    identity = ObjectIdentifier(owner)
    self.read = read
  }

  @MainActor
  public func currentDraft() -> String { read() }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
}

public struct GitPanelTransientState: Sendable, Equatable {
  public let repositoryStatuses: [GitRepositoryID: GitPanelRepositoryStatus]
  public let repositoryCandidates: [GitRepositoryID]
  public let repositoryDiscoveryPath: String?
  public let commitDraft: String
  public let commitDraftProvider: GitCommitDraftProvider?
  public let pendingRowOperations: [String: GitPanelPendingRowOperation]
  public let isBulkOperationPending: Bool
  public let isCommitPending: Bool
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
  public let remoteSyncAvailability: GitRemoteSyncActionAvailability?
  /// The Changes tab's scope; not persisted, and Uncommitted after a repository change.
  public let diffScope: CapturedDiffSource
  public let diffScopeHistory: GitDiffScopeHistory

  public init(
    repositoryCandidates: [GitRepositoryID] = [],
    repositoryDiscoveryPath: String? = nil,
    repositoryStatuses: [GitRepositoryID: GitPanelRepositoryStatus] = [:],
    commitDraft: String = "",
    commitDraftProvider: GitCommitDraftProvider? = nil,
    pendingRowOperations: [String: GitPanelPendingRowOperation] = [:],
    isBulkOperationPending: Bool = false,
    isCommitPending: Bool = false,
    inlineFailure: GitPanelInlineFailure? = nil,
    stashInlineNotification: GitPanelInlineFailure? = nil,
    ownerRepositoryKey: GitRepositoryKey? = nil,
    repositoryKey: String? = nil,
    stashPickerOwnerID: String? = nil,
    selectedTab: GitPanelTab = .diff,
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
    remoteSyncAvailability: GitRemoteSyncActionAvailability? = nil,
    diffScope: CapturedDiffSource = .uncommitted,
    diffScopeHistory: GitDiffScopeHistory = .loading
  ) {
    self.repositoryCandidates = repositoryCandidates
    self.repositoryDiscoveryPath = repositoryDiscoveryPath
    self.repositoryStatuses = repositoryStatuses
    self.commitDraft = commitDraft
    self.commitDraftProvider = commitDraftProvider
    self.pendingRowOperations = pendingRowOperations
    self.isBulkOperationPending = isBulkOperationPending
    self.isCommitPending = isCommitPending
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
    self.remoteSyncAvailability = remoteSyncAvailability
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
      hasRepositorySnapshot && sections.isEmpty ? "Loading diff…" : nil
    case .revalidating:
      nil
    case .failed:
      hasRepositorySnapshot
        ? "Diff refresh failed. Showing cached data."
        : "Diff unavailable."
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
