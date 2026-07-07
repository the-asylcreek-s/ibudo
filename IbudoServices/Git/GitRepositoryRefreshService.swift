import Foundation
import IbudoCore

public final class GitRepositoryRefreshService: @unchecked Sendable {
  private let repositoryStore: GitRepositoryStore
  private let commandRunner: GitCommandRunning
  private let diagnostics: GitDiagnostics?
  private let timeout: TimeInterval
  private let maxHistoryCount: Int
  private let maxStashCount: Int

  public init(
    repositoryStore: GitRepositoryStore,
    commandRunner: GitCommandRunning = GitProcessCommandRunner(),
    diagnostics: GitDiagnostics? = nil,
    timeout: TimeInterval = 5,
    maxHistoryCount: Int = 50,
    maxStashCount: Int = 20
  ) {
    self.repositoryStore = repositoryStore
    self.commandRunner = commandRunner
    self.diagnostics = diagnostics
    self.timeout = timeout
    self.maxHistoryCount = max(0, maxHistoryCount)
    self.maxStashCount = max(0, maxStashCount)
  }

  public func refresh(
    repoRoot: String,
    operationID: GitOperationID? = nil,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    panelMode: String? = nil,
    diffSource: String? = nil
  ) async -> GitRepositoryRefreshOutcome {
    let request = await repositoryStore.beginRefresh(
      repoRoot: repoRoot,
      operationID: operationID,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      panelMode: panelMode,
      diffSource: diffSource
    )
    let result = await readSnapshot(repoRoot: request.repoRoot, requestID: request.requestID)
    return await repositoryStore.completeRefresh(request: request, result: result)
  }

  private func readSnapshot(
    repoRoot: String,
    requestID: GitRequestID
  ) async -> Result<GitRepositorySnapshot, GitContractError> {
    let statusData = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .status,
      arguments: [
        "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignored=matching",
      ]
    )
    let statusOutput: Data
    switch statusData {
    case .success(let output):
      statusOutput = output
    case .failure(let error):
      return .failure(error)
    }

    let status = GitStatusParser.parseStatus(statusOutput, repoRoot: repoRoot)
    let statusSnapshot: (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot)
    switch status {
    case .success(let snapshot):
      statusSnapshot = snapshot
    case .failure(let error):
      return .failure(error)
    }

    let historyData = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .history,
      arguments: [
        "log",
        "--max-count=\(maxHistoryCount)",
        "--date=iso-strict",
        "--format=\(GitParseFormat.historyPrettyFormat)",
      ]
    )
    let historyOutput: Data
    switch historyData {
    case .success(let output):
      historyOutput = output
    case .failure(let error):
      return .failure(error)
    }

    let history = GitHistoryParser.parseHistory(historyOutput, repoRoot: repoRoot)
    let recentHistory: [GitHistoryEntry]
    switch history {
    case .success(let entries):
      recentHistory = entries
    case .failure(let error):
      return .failure(error)
    }

    let stashData = await runRead(
      repoRoot: repoRoot,
      requestID: requestID,
      family: .stash,
      arguments: [
        "stash",
        "list",
        "--format=\(GitParseFormat.stashPrettyFormat)",
        "--max-count=\(maxStashCount)",
      ]
    )
    let stashOutput: Data
    switch stashData {
    case .success(let output):
      stashOutput = output
    case .failure(let error):
      return .failure(error)
    }

    let stash = GitStashParser.parseStash(stashOutput, repoRoot: repoRoot)
    let stashes: [GitStashEntry]
    switch stash {
    case .success(let entries):
      stashes = entries
    case .failure(let error):
      return .failure(error)
    }

    return .success(
      GitRepositorySnapshot(
        repositoryID: GitRepositoryID(root: repoRoot),
        displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
        branch: statusSnapshot.branch,
        workingTree: statusSnapshot.workingTree,
        recentHistory: recentHistory,
        stashes: stashes,
        availability: GitRepositoryAvailability(state: .available)
      )
    )
  }

  private func runRead(
    repoRoot: String,
    requestID: GitRequestID,
    family: GitOperationFamily,
    arguments: [String]
  ) async -> Result<Data, GitContractError> {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot,
        arguments: arguments,
        timeout: timeout,
        requestID: requestID
      )
    )
    guard result.succeeded else {
      if Self.isEmptyHistoryFailure(result, family: family) {
        return .success(Data())
      }
      let error = commandError(result, repoRoot: repoRoot, family: family)
      diagnostics?.recordCommandFailure(error)
      return .failure(error)
    }
    return .success(result.stdout)
  }

  private func commandError(
    _ result: GitCommandResult,
    repoRoot: String,
    family: GitOperationFamily
  ) -> GitContractError {
    if result.cancelled {
      return GitContractError(
        code: .cancelled,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_\(family.rawValue)_cancelled",
        retrySuitability: .retryable,
        message: "Git \(family.rawValue) read was cancelled.",
        redactedCommandSummary: result.commandSummary
      )
    }

    if result.timedOut {
      return GitContractError(
        code: .timeout,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_\(family.rawValue)_timeout",
        retrySuitability: .retryable,
        message: "Git \(family.rawValue) read timed out.",
        redactedCommandSummary: result.commandSummary
      )
    }

    if result.exitCode == 127 {
      return GitContractError(
        code: .gitUnavailable,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_unavailable",
        retrySuitability: .retryAfterUserAction,
        message: "Local Git executable is unavailable.",
        redactedCommandSummary: result.commandSummary
      )
    }

    return GitErrorClassifier.readFailure(
      repoRoot: repoRoot,
      operationFamily: family,
      result: result
    )
  }

  private static func isEmptyHistoryFailure(
    _ result: GitCommandResult,
    family: GitOperationFamily
  ) -> Bool {
    guard family == .history,
      result.exitCode == 128,
      result.timedOut == false,
      result.cancelled == false
    else {
      return false
    }

    let stderr = result.stderrPreview.lowercased()
    return stderr.contains("does not have any commits yet")
      || stderr.contains("bad default revision 'head'")
  }

}
