import Foundation
import IbudoCore

public enum GitErrorClassifier {
  public static func uncertainOutcome(repoRoot: String, family: GitOperationFamily)
    -> GitContractError
  {
    GitContractError(
      code: .commandFailed, repoRoot: repoRoot, operationFamily: family,
      diagnosticCode: "git_outcome_uncertain", retrySuitability: .notRetryable,
      message: "Git completion was lost. Refresh repository state before another operation.")
  }

  /// For an operation that had not reached Git when its server went away.
  static func connectionDropped(repoRoot: String, family: GitOperationFamily) -> GitContractError {
    GitContractError(
      code: .commandFailed, repoRoot: repoRoot, operationFamily: family,
      diagnosticCode: "git_connection_dropped", retrySuitability: .retryAfterUserAction,
      message: "The connection dropped before this could start, so nothing changed.")
  }

  public static func pathNotAbsolute(originalPath: String) -> GitContractError {
    GitContractError(
      code: .pathNotAbsolute,
      originalPath: originalPath,
      operationFamily: .refresh,
      diagnosticCode: "git_path_not_absolute",
      retrySuitability: .notRetryable,
      message: "Git repository resolution requires an absolute local path."
    )
  }

  public static func pathMissing(originalPath: String) -> GitContractError {
    GitContractError(
      code: .pathMissing,
      originalPath: originalPath,
      operationFamily: .refresh,
      diagnosticCode: "git_path_missing",
      retrySuitability: .retryAfterUserAction,
      message: "The repository path does not exist."
    )
  }

  public static func remoteGitUnavailable(originalPath: String) -> GitContractError {
    GitContractError(
      code: .remoteGitUnavailable,
      originalPath: originalPath,
      operationFamily: .remote,
      diagnosticCode: "git_remote_unavailable",
      retrySuitability: .notRetryable,
      message: "Remote Git contexts are unavailable for local repository resolution."
    )
  }

  public static func parseFailure(
    repoRoot: String?,
    originalPath: String? = nil,
    operationFamily: GitOperationFamily,
    diagnosticCode: String,
    message: String,
    redactedCommandSummary: String? = nil
  ) -> GitContractError {
    GitContractError(
      code: .parseFailed,
      repoRoot: repoRoot,
      originalPath: originalPath,
      operationFamily: operationFamily,
      diagnosticCode: diagnosticCode,
      retrySuitability: .notRetryable,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: GitDiagnosticText.commandSummary(redactedCommandSummary)
    )
  }

  public static func commandFailed(
    repoRoot: String?,
    originalPath: String? = nil,
    operationFamily: GitOperationFamily,
    message: String,
    redactedCommandSummary: String? = nil
  ) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      originalPath: originalPath,
      operationFamily: operationFamily,
      diagnosticCode: "git_command_failed",
      retrySuitability: .retryable,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: GitDiagnosticText.commandSummary(redactedCommandSummary)
    )
  }

  public static func readFailure(
    repoRoot: String,
    operationFamily: GitOperationFamily,
    endpoint: GitRepositoryEndpoint = .local,
    result: GitCommandResult
  ) -> GitContractError {
    if readFailurePathIsMissing(
      repoRoot: repoRoot, stderr: result.stderrPreview, endpoint: endpoint)
    {
      return GitContractError(
        code: .pathMissing,
        repoRoot: repoRoot,
        originalPath: repoRoot,
        operationFamily: operationFamily,
        diagnosticCode: "git_path_missing",
        retrySuitability: .retryAfterUserAction,
        message: "The repository path does not exist.",
        redactedCommandSummary: GitDiagnosticText.commandSummary(result.commandSummary)
      )
    }

    if readFailureIsNotRepository(
      result.stderrPreview,
      repoRoot: repoRoot,
      exitCode: result.exitCode, endpoint: endpoint
    ) {
      return GitContractError(
        code: .notARepository,
        repoRoot: repoRoot,
        originalPath: repoRoot,
        operationFamily: operationFamily,
        diagnosticCode: "git_not_a_repository",
        retrySuitability: .notRetryable,
        message: "The path is not inside a Git repository.",
        redactedCommandSummary: GitDiagnosticText.commandSummary(result.commandSummary)
      )
    }

    return GitContractError(
      code: .repoUnavailable,
      repoRoot: repoRoot,
      operationFamily: operationFamily,
      diagnosticCode: "git_repo_unavailable",
      retrySuitability: .retryable,
      message: GitDiagnosticText.domainMessage(
        result.stderrPreview.isEmpty
          ? "Git \(operationFamily.rawValue) read failed." : result.stderrPreview
      ),
      redactedCommandSummary: GitDiagnosticText.commandSummary(result.commandSummary)
    )
  }

  public static func staleResult(
    repoRoot: String?,
    originalPath: String? = nil,
    operationFamily: GitOperationFamily,
    message: String,
    redactedCommandSummary: String? = nil
  ) -> GitContractError {
    GitContractError(
      code: .staleResult,
      repoRoot: repoRoot,
      originalPath: originalPath,
      operationFamily: operationFamily,
      diagnosticCode: "git_stale_result",
      retrySuitability: .retryable,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: GitDiagnosticText.commandSummary(redactedCommandSummary)
    )
  }

  public static func operationBusy(
    repoRoot: String?,
    originalPath: String? = nil,
    operationFamily: GitOperationFamily,
    message: String,
    redactedCommandSummary: String? = nil
  ) -> GitContractError {
    GitContractError(
      code: .operationBusy,
      repoRoot: repoRoot,
      originalPath: originalPath,
      operationFamily: operationFamily,
      diagnosticCode: "git_operation_busy",
      retrySuitability: .retryAfterUserAction,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: GitDiagnosticText.commandSummary(redactedCommandSummary)
    )
  }

  public static func operationFailure(
    _ error: Error,
    request: GitOperationRequest
  ) -> GitContractError {
    if error is CancellationError {
      return GitContractError(
        code: .cancelled,
        repoRoot: request.repoRoot,
        operationFamily: request.family,
        diagnosticCode: "git_operation_cancelled",
        retrySuitability: request.retrySuitability,
        message: "Git operation was cancelled.",
        redactedCommandSummary: GitDiagnosticText.commandSummary(operationSummary(for: request))
      )
    }

    return GitContractError(
      code: .commandFailed,
      repoRoot: request.repoRoot,
      operationFamily: request.family,
      diagnosticCode: "git_operation_failed",
      retrySuitability: request.retrySuitability,
      message: GitDiagnosticText.domainMessage(
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)),
      redactedCommandSummary: GitDiagnosticText.commandSummary(operationSummary(for: request))
    )
  }

  public static func resolutionFailure(
    originalPath: String,
    candidateDirectory: String,
    result: GitCommandResult
  ) -> GitContractError {
    if result.cancelled {
      return GitContractError(
        code: .cancelled,
        repoRoot: candidateDirectory,
        originalPath: originalPath,
        operationFamily: .refresh,
        diagnosticCode: "git_resolution_cancelled",
        retrySuitability: .retryable,
        message: "Git repository resolution was cancelled.",
        redactedCommandSummary: result.commandSummary
      )
    }

    if result.timedOut {
      return GitContractError(
        code: .timeout,
        repoRoot: candidateDirectory,
        originalPath: originalPath,
        operationFamily: .refresh,
        diagnosticCode: "git_resolution_timeout",
        retrySuitability: .retryable,
        message: "Git repository resolution timed out.",
        redactedCommandSummary: result.commandSummary
      )
    }

    if result.exitCode == 127 {
      return GitContractError(
        code: .gitUnavailable,
        repoRoot: candidateDirectory,
        originalPath: originalPath,
        operationFamily: .refresh,
        diagnosticCode: "git_unavailable",
        retrySuitability: .retryAfterUserAction,
        message: "Local Git executable is unavailable.",
        redactedCommandSummary: result.commandSummary
      )
    }

    let stderr = result.stderrPreview.lowercased()
    if readFailureIsNotRepository(
      stderr, repoRoot: candidateDirectory, exitCode: result.exitCode, endpoint: .local)
    {
      return GitContractError(
        code: .notARepository,
        repoRoot: candidateDirectory,
        originalPath: originalPath,
        operationFamily: .refresh,
        diagnosticCode: "git_not_a_repository",
        retrySuitability: .notRetryable,
        message: "The path is not inside a Git repository.",
        redactedCommandSummary: result.commandSummary
      )
    }

    return GitContractError(
      code: .repoUnavailable,
      repoRoot: candidateDirectory,
      originalPath: originalPath,
      operationFamily: .refresh,
      diagnosticCode: "git_resolution_failed",
      retrySuitability: .retryable,
      message: "Git repository resolution failed.",
      redactedCommandSummary: result.commandSummary
    )
  }

  public static func availabilityReason(for error: GitContractError) -> GitAvailabilityReason {
    switch error.code {
    case .gitUnavailable:
      return .gitUnavailable
    case .pathNotAbsolute:
      return .pathNotAbsolute
    case .pathMissing:
      return .pathMissing
    case .notARepository:
      return .notARepository
    case .remoteGitUnavailable:
      return .remoteGitUnavailable
    case .operationBusy:
      return .operationBusy
    default:
      return .repoUnavailable
    }
  }

  private static func operationSummary(for request: GitOperationRequest) -> String {
    let scope = [
      request.family.rawValue, request.operationID.rawValue, request.requestID?.rawValue,
    ]
    .compactMap { $0 }
    .joined(separator: " ")
    return "git operation \(scope)"
  }

  private static func readFailurePathIsMissing(
    repoRoot: String, stderr: String, endpoint: GitRepositoryEndpoint
  ) -> Bool {
    let normalized = stderr.lowercased()
    return normalized.contains("cannot change to")
      && (normalized.contains("no such file or directory") || normalized.contains("does not exist"))
  }

  private static func readFailureIsNotRepository(
    _ stderr: String,
    repoRoot: String,
    exitCode: Int32, endpoint: GitRepositoryEndpoint
  ) -> Bool {
    let normalized = stderr.lowercased()
    if normalized.contains("not a git repository")
      || normalized.contains("not a git work tree")
      || normalized.contains("not in a git directory")
      || normalized.contains("no git repository")
    {
      return true
    }

    return false
  }
}
