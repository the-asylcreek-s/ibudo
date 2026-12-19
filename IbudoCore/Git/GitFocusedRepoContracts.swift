import Foundation

public enum GitFocusedRepoUnavailableReason: String, Sendable, Codable, Equatable, CaseIterable {
  case noTerminalContext = "no_terminal_context"
  /// The focused pane has no folder, such as a browser.
  case noFolder = "no_folder"
  case noLocalCWD = "no_local_cwd"
  case noRemoteCWD = "no_remote_cwd"
  case remoteGitUnavailable = "remote_git_unavailable"
  case workspaceServerUnavailable = "workspace_server_unavailable"
  case pathMissing = "path_missing"
  case pathNotAbsolute = "path_not_absolute"
  case notARepository = "not_a_repository"
  case gitUnavailable = "git_unavailable"
  case repoUnavailable = "repo_unavailable"
  case refreshFailed = "refresh_failed"
  case staleResult = "stale_result"
}

public enum GitFocusedRepoPathKind: String, Sendable, Codable, Equatable, CaseIterable {
  case repositoryRoot = "repository_root"
  case directory
  case file
}

public struct GitFocusedRepoTarget: Sendable, Codable, Equatable {
  public let endpoint: GitRepositoryEndpoint?
  public let executionID: String?
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let sourcePaneTitle: String
  public let sourcePaneIndex: Int
  /// The folder that started this target. A local target may follow the focused pane to another
  /// folder of the same repository without updating it, so never use it as the focused pane's folder.
  public let localCWD: String
  public let cwdSource: TerminalContextCWDSource
  /// The shared provider resource revision, not the snapshot publication revision.
  public let terminalProviderGeneration: UInt64?

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    sourcePaneTitle: String,
    sourcePaneIndex: Int,
    localCWD: String,
    cwdSource: TerminalContextCWDSource,
    terminalProviderGeneration: UInt64? = nil,
    endpoint: GitRepositoryEndpoint? = nil,
    executionID: String? = nil
  ) {
    self.endpoint = endpoint
    self.executionID = executionID
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.sourcePaneTitle = sourcePaneTitle
    self.sourcePaneIndex = sourcePaneIndex
    self.localCWD = localCWD
    self.cwdSource = cwdSource
    self.terminalProviderGeneration = terminalProviderGeneration
  }
}

extension GitFocusedRepoContext {
  /// A local target is the folder, whichever pane shows it; a remote one belongs to its pane.
  public var belongsToSourcePane: Bool { repositoryID.endpoint != .local }
}

public struct GitFocusedRepoContext: Sendable, Codable, Equatable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let sourcePaneTitle: String
  public let sourcePaneIndex: Int
  public let localCWD: String
  public let cwdSource: TerminalContextCWDSource
  /// Retained across presentation updates so captured actions keep their resource authority.
  public let terminalProviderGeneration: UInt64?
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let pathKind: GitFocusedRepoPathKind?
  public let snapshot: GitRepositorySnapshot?
  public let resolvedAt: Date
  public let requestID: GitRequestID
  public let contextGeneration: Int
  /// Which working tree files changed, for consumers that re-read only those. Nil carries no path
  /// information, so a consumer re-reads everything.
  public var contentChanges: GitContentChangeLog?

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    sourcePaneTitle: String,
    sourcePaneIndex: Int,
    localCWD: String,
    cwdSource: TerminalContextCWDSource,
    terminalProviderGeneration: UInt64? = nil,
    repositoryID: GitRepositoryID,
    repoRoot: String,
    pathKind: GitFocusedRepoPathKind? = nil,
    snapshot: GitRepositorySnapshot? = nil,
    resolvedAt: Date,
    requestID: GitRequestID,
    contextGeneration: Int,
    contentChanges: GitContentChangeLog? = nil
  ) {
    let canonicalRoot = repositoryID.root
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.sourcePaneTitle = sourcePaneTitle
    self.sourcePaneIndex = sourcePaneIndex
    self.localCWD = localCWD
    self.cwdSource = cwdSource
    self.terminalProviderGeneration = terminalProviderGeneration
    self.repositoryID = repositoryID
    self.repoRoot = canonicalRoot
    self.pathKind = pathKind
    self.snapshot = snapshot
    self.resolvedAt = resolvedAt
    self.requestID = requestID
    self.contextGeneration = contextGeneration
    self.contentChanges = contentChanges
  }
}

public struct GitFocusedRepoUnavailableState: Sendable, Codable, Equatable {
  public let reason: GitFocusedRepoUnavailableReason
  public let target: GitFocusedRepoTarget?
  public let requestID: GitRequestID?
  public let diagnosticCode: String?

  public init(
    reason: GitFocusedRepoUnavailableReason,
    target: GitFocusedRepoTarget? = nil,
    requestID: GitRequestID? = nil,
    diagnosticCode: String? = nil
  ) {
    self.reason = reason
    self.target = target
    self.requestID = requestID
    self.diagnosticCode = diagnosticCode
  }
}

public enum GitFocusedRepoState: Sendable, Codable, Equatable {
  case unavailable(GitFocusedRepoUnavailableState)
  case resolving(target: GitFocusedRepoTarget, requestID: GitRequestID)
  case resolved(GitFocusedRepoContext)
  case refreshFailed(context: GitFocusedRepoContext, error: GitContractError)
}

public enum GitFocusedRepoPanelState: Sendable, Codable, Equatable {
  case unavailable(GitFocusedRepoUnavailableState)
  case resolving(target: GitFocusedRepoTarget)
  case resolved(GitFocusedRepoContext)
  case refreshFailed(context: GitFocusedRepoContext, reason: GitFocusedRepoUnavailableReason)
}
