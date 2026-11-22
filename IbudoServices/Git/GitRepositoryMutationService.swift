import Foundation
import IbudoCore

public final class GitRepositoryMutationService: @unchecked Sendable {
  let commandRunner: GitCommandRunning
  let operationQueue: GitOperationQueue
  let diagnostics: GitDiagnostics?
  let timeout: TimeInterval
  let commitTimeout: TimeInterval

  public init(
    commandRunner: GitCommandRunning = GitProcessCommandRunner(),
    operationQueue: GitOperationQueue,
    diagnostics: GitDiagnostics? = nil,
    timeout: TimeInterval = 5,
    commitTimeout: TimeInterval = 300
  ) {
    self.commandRunner = commandRunner
    self.operationQueue = operationQueue
    self.diagnostics = diagnostics
    self.timeout = timeout
    self.commitTimeout = commitTimeout
  }

  public func stageFile(
    repoRoot: String,
    file: GitChangedFile,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .stage)
    let pathspecs = try Self.validatedPathspecs(file: file, repoRoot: canonicalRoot, family: .stage)
    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .stage,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["--literal-pathspecs", "add", "--"] + pathspecs,
      refreshDomains: [.status]
    )
  }

  public func unstageFile(
    repoRoot: String,
    file: GitChangedFile,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .unstage)
    let pathspecs = try Self.validatedPathspecs(
      file: file, repoRoot: canonicalRoot, family: .unstage)
    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .unstage,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["--literal-pathspecs", "reset", "--"] + pathspecs,
      refreshDomains: [.status]
    )
  }

  public func stageFiles(
    repoRoot: String,
    files: [GitChangedFile],
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .stage)
    let pathspecs = try Self.validatedPathspecs(
      files: files, repoRoot: canonicalRoot, family: .stage)
    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .stage,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["--literal-pathspecs", "add", "--"] + pathspecs,
      refreshDomains: [.status]
    )
  }

  public func unstageFiles(
    repoRoot: String,
    files: [GitChangedFile],
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .unstage)
    let pathspecs = try Self.validatedPathspecs(
      files: files, repoRoot: canonicalRoot, family: .unstage)
    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .unstage,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["--literal-pathspecs", "reset", "--"] + pathspecs,
      refreshDomains: [.status]
    )
  }

  public func stageAll(
    repoRoot: String,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    repositoryFiles: (any GitRepositoryFiles)? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .stage)
    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .stage,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["add", "--all"],
      refreshDomains: [.status],
      beforeCommand: { [commandRunner, operationQueue] in
        let conflicts = GitConflictResolutionService(repositoryID: commandRunner.repositoryID(forRoot: canonicalRoot),
          commandRunner: commandRunner, files: repositoryFiles ?? GitLocalRepositoryFiles(commandRunner: commandRunner),
          operationQueue: operationQueue)
        try await conflicts.validateStageAll()
      }
    )
  }

  public func unstageAll(
    repoRoot: String,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .unstage)
    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .unstage,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["reset", "--"],
      refreshDomains: [.status]
    )
  }

  public func commit(
    repoRoot: String,
    message: String,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil,
    amend: Bool = false,
    expectedHead: GitObjectID? = nil,
    expectedBranch: String? = nil,
    beforeCommand: (@Sendable () async throws -> Void)? = nil
  ) async throws -> GitOperationCompletion {
    let canonicalRoot = try validatedRepoRoot(repoRoot, family: .commit)
    guard !amend || expectedHead != nil else {
      throw Self.contractError(repoRoot: canonicalRoot, family: .commit,
        diagnosticCode: "git_amend_head_unavailable", message: "Refresh the repository before amending.")
    }
    let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmedMessage.isEmpty == false else {
      throw Self.contractError(
        repoRoot: canonicalRoot,
        family: .commit,
        diagnosticCode: "git_commit_message_empty",
        message: "Git commit requires a non-empty message."
      )
    }

    return try await runMutation(
      repoRoot: canonicalRoot,
      family: .commit,
      operationID: operationID,
      requestID: requestID ?? GitRequestID(operationID.rawValue),
      arguments: ["commit"] + (amend ? ["--amend"] : []) + ["--message", trimmedMessage],
      refreshDomains: [.branch, .status, .history],
      expectedHead: amend ? expectedHead : nil,
      expectedBranch: expectedBranch
    )
  }

  private func runMutation(
    repoRoot: String,
    family: GitOperationFamily,
    operationID: GitOperationID,
    requestID: GitRequestID,
    arguments: [String],
    refreshDomains: Set<GitOperationRefreshDomain>,
    expectedHead: GitObjectID? = nil,
    expectedBranch: String? = nil,
    beforeCommand: (@Sendable () async throws -> Void)? = nil
  ) async throws -> GitOperationCompletion {
    let request = GitOperationRequest(
      operationID: operationID,
      family: family,
      repoRoot: repoRoot,
      repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
      requestID: requestID,
      retrySuitability: .notRetryable
    )

    let timeout = family == .commit ? commitTimeout : self.timeout
    return try await operationQueue.enqueue(request) {
      [commandRunner, diagnostics, timeout] context in
      if let expectedHead {
        let branch = await commandRunner.run(GitCommandRequest(repoRoot: context.request.repoRoot,
          repositoryID: context.request.repositoryID, arguments: ["symbolic-ref", "--quiet", "HEAD"],
          timeout: min(timeout, 5), requestID: requestID))
        let detached = branch.exitCode == 1 && branch.didStart && !branch.timedOut
          && !branch.cancelled && !branch.outcomeUncertain
        guard branch.succeeded || detached else {
          throw Self.commandError(branch, repoRoot: context.request.repoRoot, family: family)
        }
        let actualBranch = branch.succeeded
          ? String(data: branch.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        guard actualBranch == expectedBranch.map({ "refs/heads/" + $0 }) else {
          throw Self.contractError(repoRoot: context.request.repoRoot, family: .commit,
            diagnosticCode: "git_amend_head_changed", message: "The branch changed. Refresh before amending.")
        }
        let head = await commandRunner.run(GitCommandRequest(repoRoot: context.request.repoRoot,
          repositoryID: context.request.repositoryID, arguments: ["rev-parse", "--verify", "HEAD"],
          timeout: min(timeout, 5), requestID: requestID))
        guard head.succeeded else {
          throw Self.commandError(head, repoRoot: context.request.repoRoot, family: family)
        }
        guard String(data: head.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == expectedHead.rawValue else {
          throw Self.contractError(repoRoot: context.request.repoRoot, family: .commit,
            diagnosticCode: "git_amend_head_changed", message: "HEAD changed. Refresh and review the last commit before amending.")
        }
      }
      try await beforeCommand?()
      let commandRequest = GitCommandRequest(
        repoRoot: context.request.repoRoot, repositoryID: commandRunner.repositoryID(forRoot: context.request.repoRoot),
        arguments: arguments,
        timeout: timeout,
        requestID: requestID
      )
      let result = await commandRunner.run(commandRequest)
      guard result.succeeded else {
        let error = Self.commandError(result, repoRoot: context.request.repoRoot, family: family)
        diagnostics?.recordCommandFailure(error)
        if result.didStart || result.outcomeUncertain {
          return GitOperationCompletion(
            refreshDomains: refreshDomains, commandStartedDisposition: .failed(error),
            commandStartObserved: result.didStart, outcomeUncertain: result.outcomeUncertain)
        }
        throw error
      }
      return GitOperationCompletion(
        refreshDomains: refreshDomains, commandStartedDisposition: .succeeded)
    }
  }

  func validatedRepoRoot(_ repoRoot: String, family: GitOperationFamily) throws
    -> String
  {
    guard repoRoot.isEmpty == false else {
      throw Self.contractError(
        repoRoot: nil,
        family: family,
        diagnosticCode: "git_repo_root_invalid",
        message: "Git mutation requires an absolute repository root."
      )
    }

    guard (repoRoot as NSString).isAbsolutePath else {
      throw Self.contractError(
        repoRoot: nil,
        family: family,
        diagnosticCode: "git_repo_root_invalid",
        message: "Git mutation requires an absolute repository root."
      )
    }
    return commandRunner.repositoryID(forRoot: repoRoot).root
  }

  private static func validatedPathspecs(
    file: GitChangedFile,
    repoRoot: String,
    family: GitOperationFamily
  ) throws -> [String] {
    var pathspecs: [String] = []
    // Only a rename on the side being moved needs its old path; a copy's source is an
    // unrelated file, and an already staged rename's old path is gone from the index.
    let movesRename =
      family == .stage ? file.unstagedState == .renamed : file.stagedState == .renamed
    if let oldPath = file.oldPath, movesRename {
      pathspecs.append(try validatedFilePath(oldPath, repoRoot: repoRoot, family: family))
    }
    let currentPath = try validatedFilePath(file.path, repoRoot: repoRoot, family: family)
    if pathspecs.contains(currentPath) == false {
      pathspecs.append(currentPath)
    }
    return pathspecs
  }

  private static func validatedPathspecs(
    files: [GitChangedFile],
    repoRoot: String,
    family: GitOperationFamily
  ) throws -> [String] {
    let pathspecs = try files.flatMap {
      try validatedPathspecs(file: $0, repoRoot: repoRoot, family: family)
    }
    var seen = Set<String>()
    let uniquePathspecs = pathspecs.reduce(into: [String]()) { result, path in
      if seen.insert(path).inserted {
        result.append(path)
      }
    }
    guard !uniquePathspecs.isEmpty else {
      throw contractError(
        repoRoot: repoRoot,
        family: family,
        diagnosticCode: "git_empty_pathspecs",
        message: "Git file mutation requires at least one repository-relative file path."
      )
    }
    return uniquePathspecs
  }

  private static func validatedFilePath(
    _ path: String,
    repoRoot: String,
    family: GitOperationFamily
  ) throws -> String {
    let invalid =
      path.isEmpty
      || path.contains("\0")
      || (path as NSString).isAbsolutePath
      || path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    guard invalid == false else {
      throw contractError(
        repoRoot: repoRoot,
        originalPath: path,
        family: family,
        diagnosticCode: "git_invalid_pathspec",
        message: "Git file mutation requires a repository-relative file path."
      )
    }
    return path
  }

  static func commandError(
    _ result: GitCommandResult,
    repoRoot: String,
    family: GitOperationFamily
  ) -> GitContractError {
    if result.outcomeUncertain {
      return GitErrorClassifier.uncertainOutcome(repoRoot: repoRoot, family: family)
    }
    if result.cancelled {
      return GitContractError(
        code: .cancelled,
        repoRoot: repoRoot,
        operationFamily: family,
        diagnosticCode: "git_\(family.rawValue)_cancelled",
        retrySuitability: .retryable,
        message: "Git \(family.rawValue) mutation was cancelled.",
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
        message: "Git \(family.rawValue) mutation timed out.",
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

    return GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: family,
      diagnosticCode: "git_\(family.rawValue)_failed",
      retrySuitability: .retryable,
      message: GitDiagnosticText.domainMessage(
        result.stderrPreview.isEmpty
          ? "Git \(family.rawValue) mutation failed." : result.stderrPreview
      ),
      redactedCommandSummary: result.commandSummary
    )
  }

  static func contractError(
    repoRoot: String?,
    originalPath: String? = nil,
    family: GitOperationFamily,
    diagnosticCode: String,
    message: String
  ) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      originalPath: originalPath,
      operationFamily: family,
      diagnosticCode: diagnosticCode,
      retrySuitability: .notRetryable,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: nil
    )
  }
}
