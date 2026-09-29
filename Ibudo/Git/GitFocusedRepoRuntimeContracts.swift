import IbudoCore
import IbudoServices

typealias GitFocusedRepoRuntimeResolver =
  @Sendable (String, GitRequestID) async -> GitRepositoryResolution
typealias GitFocusedRepoRuntimeRefresher =
  @Sendable (GitFocusedRepoRuntimeRefreshRequest) async -> GitRepositoryRefreshOutcome
typealias GitFocusedRepoRuntimeCacheLookup =
  @Sendable (GitRepositoryID) async -> GitRepositoryStoreModel?
typealias GitFocusedRepoRefreshResolution =
  @MainActor @Sendable (Set<GitRepositoryRefreshSlice>) -> Void
typealias GitFocusedRepoCoordinatedRefresh =
  @MainActor @Sendable (
    GitRepositoryID,
    GitRepositoryRefreshEffect,
    GitSidebarRefreshReceipt?,
    GitFocusedRepoRefreshResolution
  ) async -> GitFocusedRepoRefreshAcceptance

struct GitFocusedRepoRefreshAcceptance: Sendable, Equatable {
  let accepted: Bool
  let diagnosticCode: String?

  static let unavailable = GitFocusedRepoRefreshAcceptance(
    accepted: false,
    diagnosticCode: "git_refresh_not_accepted"
  )

  static let superseded = GitFocusedRepoRefreshAcceptance(
    accepted: false,
    diagnosticCode: "git_stash_action_superseded"
  )
}

enum GitFocusedRepoPanelTab: String, Sendable, Codable, Equatable {
  case changes
  case history
}

struct GitFocusedRepoRuntimeRefreshRequest: Sendable, Equatable {
  let repoRoot: String
  let slices: Set<GitRepositoryRefreshSlice>
  let operationID: GitOperationID?
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let sourcePaneContentID: PaneContentID
  let panelMode: PanelModeID
  let diffSource: String?
}
