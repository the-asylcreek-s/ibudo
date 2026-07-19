import Foundation

public enum GitFocusedRepoUnavailableReason: String, Sendable, Codable, Equatable, CaseIterable {
  case noTerminalContext = "no_terminal_context"
  case noLocalCWD = "no_local_cwd"
  case remoteGitUnavailable = "remote_git_unavailable"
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
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let sourcePaneTitle: String
  public let sourcePaneIndex: Int
  public let localCWD: String
  public let cwdSource: TerminalContextCWDSource
  public let terminalProviderGeneration: UInt64?

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    sourcePaneTitle: String,
    sourcePaneIndex: Int,
    localCWD: String,
    cwdSource: TerminalContextCWDSource,
    terminalProviderGeneration: UInt64? = nil
  ) {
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

public struct GitFocusedRepoContext: Sendable, Codable, Equatable {
  public let workspaceID: WorkspaceID
  public let workspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let sourcePaneTitle: String
  public let sourcePaneIndex: Int
  public let localCWD: String
  public let cwdSource: TerminalContextCWDSource
  public let terminalProviderGeneration: UInt64?
  public let repositoryID: GitRepositoryID
  public let repoRoot: String
  public let pathKind: GitFocusedRepoPathKind?
  public let snapshot: GitRepositorySnapshot?
  public let resolvedAt: Date
  public let requestID: GitRequestID
  public let contextGeneration: Int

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
    contextGeneration: Int
  ) {
    let canonicalRoot = GitRepositoryPath.canonicalRoot(repoRoot)
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.sourcePaneTitle = sourcePaneTitle
    self.sourcePaneIndex = sourcePaneIndex
    self.localCWD = localCWD
    self.cwdSource = cwdSource
    self.terminalProviderGeneration = terminalProviderGeneration
    self.repositoryID = GitRepositoryID(root: repositoryID.root)
    self.repoRoot = canonicalRoot
    self.pathKind = pathKind
    self.snapshot = snapshot
    self.resolvedAt = resolvedAt
    self.requestID = requestID
    self.contextGeneration = contextGeneration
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

public struct GitFocusedRepoTracePayload: Sendable, Codable, Equatable {
  public let workspaceID: WorkspaceID?
  public let workspaceTabID: WorkspaceTabID?
  public let sourcePaneContentID: PaneContentID?
  public let panelMode: PanelModeID?
  public let cwdSource: TerminalContextCWDSource?
  public let terminalProviderGeneration: UInt64?
  public let repoRoot: String?
  public let requestID: GitRequestID?
  public let diagnosticCode: String?

  public init(
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    sourcePaneContentID: PaneContentID? = nil,
    panelMode: PanelModeID? = nil,
    cwdSource: TerminalContextCWDSource? = nil,
    terminalProviderGeneration: UInt64? = nil,
    repoRoot: String? = nil,
    requestID: GitRequestID? = nil,
    diagnosticCode: String? = nil
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.panelMode = panelMode
    self.cwdSource = cwdSource
    self.terminalProviderGeneration = terminalProviderGeneration
    self.repoRoot = repoRoot.map(GitRepositoryPath.canonicalRoot)
    self.requestID = requestID
    self.diagnosticCode = diagnosticCode
  }
}

public enum ChangesPaneDiffMode: String, Sendable, Codable, Equatable, CaseIterable {
  case workingTreeCombined = "working_tree_combined"
}

public enum ChangesPaneDisplayMode: String, Sendable, Codable, Equatable, CaseIterable {
  case unified
}

public struct ChangesPaneRendererRestoreState: Sendable, Codable, Equatable {
  public var values: [String: String]

  public init(values: [String: String] = [:]) {
    self.values = values
  }
}

public struct ChangesPaneContext: Sendable, Codable, Equatable {
  public let repoRoot: String
  public let repositoryID: GitRepositoryID
  public let sourceWorkspaceID: WorkspaceID
  public let sourceWorkspaceTabID: WorkspaceTabID
  public let sourcePaneContentID: PaneContentID
  public let openedFromPanelMode: PanelModeID
  public let selectedFile: String?
  public let diffMode: ChangesPaneDiffMode
  public let displayMode: ChangesPaneDisplayMode
  public let rendererRestoreState: ChangesPaneRendererRestoreState

  public init(
    repoRoot: String,
    repositoryID: GitRepositoryID? = nil,
    sourceWorkspaceID: WorkspaceID,
    sourceWorkspaceTabID: WorkspaceTabID,
    sourcePaneContentID: PaneContentID,
    openedFromPanelMode: PanelModeID = .git,
    selectedFile: String? = nil,
    diffMode: ChangesPaneDiffMode = .workingTreeCombined,
    displayMode: ChangesPaneDisplayMode = .unified,
    rendererRestoreState: ChangesPaneRendererRestoreState = ChangesPaneRendererRestoreState()
  ) {
    let canonicalRoot = GitRepositoryPath.canonicalRoot(repoRoot)
    self.repoRoot = canonicalRoot
    self.repositoryID = GitRepositoryID(root: canonicalRoot)
    self.sourceWorkspaceID = sourceWorkspaceID
    self.sourceWorkspaceTabID = sourceWorkspaceTabID
    self.sourcePaneContentID = sourcePaneContentID
    self.openedFromPanelMode = openedFromPanelMode
    self.selectedFile = selectedFile
    self.diffMode = diffMode
    self.displayMode = displayMode
    self.rendererRestoreState = rendererRestoreState
  }

  public func hasSameStableIdentity(as other: ChangesPaneContext) -> Bool {
    repoRoot == other.repoRoot
      && repositoryID == other.repositoryID
      && sourceWorkspaceID == other.sourceWorkspaceID
      && sourceWorkspaceTabID == other.sourceWorkspaceTabID
      && sourcePaneContentID == other.sourcePaneContentID
      && openedFromPanelMode == other.openedFromPanelMode
      && selectedFile == other.selectedFile
      && diffMode == other.diffMode
      && displayMode == other.displayMode
  }
}
