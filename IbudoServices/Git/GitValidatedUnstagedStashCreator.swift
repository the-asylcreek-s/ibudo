import Foundation
import IbudoCore

final class GitValidatedUnstagedStashCreator: @unchecked Sendable {
  private static let patchLimit = 4_194_304
  private static let refreshDomains: Set<GitOperationRefreshDomain> = [
    .branch, .status, .stash,
  ]

  private let commandRunner: any GitCommandRunning
  private let diagnostics: GitDiagnostics?
  private let timeout: TimeInterval

  init(
    commandRunner: any GitCommandRunning,
    diagnostics: GitDiagnostics?,
    timeout: TimeInterval
  ) {
    self.commandRunner = commandRunner
    self.diagnostics = diagnostics
    self.timeout = timeout
  }

  func create(
    repoRoot: String,
    message: String?,
    requestID: GitRequestID,
    authorization: @escaping @Sendable () async -> Bool
  ) async throws -> GitOperationCompletion {
    let patch = try await read(
      repoRoot: repoRoot,
      arguments: [
        "diff", "--binary", "--full-index", "--no-ext-diff", "--no-textconv", "--",
      ],
      requestID: requestID,
      stdoutLimit: Self.patchLimit
    )
    guard !patch.isEmpty else {
      throw Self.precommandError(
        repoRoot: repoRoot,
        diagnosticCode: "git_stash_target_no_eligible_changes",
        message: "Validated unstaged creation requires current tracked unstaged changes."
      )
    }

    let stashCreateArguments = Self.stashCreateArguments(message: message)
    let created = try await read(
      repoRoot: repoRoot,
      arguments: stashCreateArguments,
      requestID: requestID,
      stdoutLimit: 128
    )
    let createdObjectID = try Self.objectID(from: created, repoRoot: repoRoot)
    let topology = try await readTopology(
      repoRoot: repoRoot,
      createdObjectID: createdObjectID,
      requestID: requestID
    )
    let secondIndex = try await commitTree(
      repoRoot: repoRoot,
      tree: topology.indexTree,
      parents: [topology.head],
      message: "Ibudo validated unstaged index",
      requestID: requestID
    )
    let stashObjectID = try await commitTree(
      repoRoot: repoRoot,
      tree: topology.worktreeTree,
      parents: [topology.indexCommit, secondIndex],
      message: Self.trimmedMessage(message) ?? "Ibudo validated unstaged changes",
      requestID: requestID
    )
    let oldStash = try await currentStashObjectID(repoRoot: repoRoot, requestID: requestID)
    _ = try await read(
      repoRoot: repoRoot,
      arguments: ["apply", "--reverse", "--check", "-"],
      standardInput: .data(patch),
      requestID: requestID,
      stdoutLimit: 128
    )
    try Task.checkCancellation()
    guard await authorization() else {
      throw Self.authorizationStale(repoRoot: repoRoot)
    }

    let updateResult = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: Self.updateRefArguments(
          stashObjectID: stashObjectID,
          oldStash: oldStash,
          message: message
        ),
        timeout: timeout,
        requestID: requestID
      ))
    if !updateResult.didStart && !updateResult.outcomeUncertain {
      throw Self.classifiedPrecommandError(updateResult, repoRoot: repoRoot)
    }
    guard updateResult.succeeded else {
      return startedCompletion(result: updateResult, repoRoot: repoRoot)
    }

    let applyResult = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: ["apply", "--reverse", "-"],
        standardInput: .data(patch),
        timeout: timeout,
        requestID: requestID
      ))
    return startedCompletion(
      result: applyResult, repoRoot: repoRoot, commandStartObserved: updateResult.didStart || applyResult.didStart)
  }

  private func readTopology(
    repoRoot: String,
    createdObjectID: GitObjectID,
    requestID: GitRequestID
  ) async throws -> StashTopology {
    let output = try await read(
      repoRoot: repoRoot,
      arguments: [
        "rev-parse", "\(createdObjectID.rawValue)^1", "\(createdObjectID.rawValue)^2",
        "\(createdObjectID.rawValue)^{tree}", "\(createdObjectID.rawValue)^2^{tree}",
      ],
      requestID: requestID,
      stdoutLimit: 320
    )
    let values = output.split(separator: 0x0A).map {
      String(decoding: $0, as: UTF8.self)
    }
    guard values.count == 4,
      let head = try? GitObjectID(values[0]),
      let indexCommit = try? GitObjectID(values[1]),
      let worktreeTree = try? GitObjectID(values[2]),
      let indexTree = try? GitObjectID(values[3])
    else {
      throw Self.precommandError(
        repoRoot: repoRoot,
        diagnosticCode: "git_stash_plumbing_invalid",
        message: "Validated unstaged stash plumbing returned invalid object identity."
      )
    }
    return StashTopology(
      head: head,
      indexCommit: indexCommit,
      worktreeTree: worktreeTree,
      indexTree: indexTree
    )
  }

  private func commitTree(
    repoRoot: String,
    tree: GitObjectID,
    parents: [GitObjectID],
    message: String,
    requestID: GitRequestID
  ) async throws -> GitObjectID {
    var arguments = ["commit-tree", tree.rawValue]
    for parent in parents {
      arguments += ["-p", parent.rawValue]
    }
    arguments += ["-m", message]
    return try Self.objectID(
      from: await read(
        repoRoot: repoRoot,
        arguments: arguments,
        requestID: requestID,
        stdoutLimit: 128
      ),
      repoRoot: repoRoot
    )
  }

  private func currentStashObjectID(
    repoRoot: String,
    requestID: GitRequestID
  ) async throws -> GitObjectID? {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: ["rev-parse", "--verify", "--quiet", "refs/stash"],
        timeout: timeout,
        requestID: requestID,
        stdoutLimit: 128
      ))
    if result.exitCode == 1, result.didStart, !result.outcomeUncertain, !result.timedOut, !result.cancelled {
      return nil
    }
    guard result.succeeded, !result.stdoutTruncated else {
      throw Self.classifiedPrecommandError(result, repoRoot: repoRoot)
    }
    return try Self.objectID(from: result.stdout, repoRoot: repoRoot)
  }

  private func read(
    repoRoot: String,
    arguments: [String],
    standardInput: GitProcessStandardInput = .closed,
    requestID: GitRequestID,
    stdoutLimit: Int
  ) async throws -> Data {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: arguments,
        standardInput: standardInput,
        timeout: timeout,
        requestID: requestID,
        stdoutLimit: stdoutLimit
      ))
    guard result.succeeded, !result.stdoutTruncated else {
      throw Self.classifiedPrecommandError(result, repoRoot: repoRoot)
    }
    return result.stdout
  }

  private func startedCompletion(
    result: GitCommandResult,
    repoRoot: String,
    commandStartObserved: Bool? = nil
  ) -> GitOperationCompletion {
    if result.succeeded {
      return GitOperationCompletion(
        refreshDomains: Self.refreshDomains,
        commandStartedDisposition: .succeeded
      )
    }
    let error = Self.startedError(result, repoRoot: repoRoot)
    diagnostics?.recordCommandFailure(error)
    return GitOperationCompletion(
      refreshDomains: Self.refreshDomains,
      commandStartedDisposition: .failed(error),
      commandStartObserved: commandStartObserved ?? result.didStart, outcomeUncertain: result.outcomeUncertain
    )
  }

  private static func stashCreateArguments(message: String?) -> [String] {
    var arguments = ["stash", "create"]
    if let message = trimmedMessage(message) {
      arguments.append(message)
    }
    return arguments
  }

  private static func updateRefArguments(
    stashObjectID: GitObjectID,
    oldStash: GitObjectID?,
    message: String?
  ) -> [String] {
    let reflogMessage = trimmedMessage(message) ?? "Ibudo validated unstaged changes"
    var arguments = [
      "update-ref", "--create-reflog", "-m", reflogMessage, "refs/stash",
      stashObjectID.rawValue,
    ]
    arguments.append(
      oldStash?.rawValue ?? String(repeating: "0", count: stashObjectID.rawValue.count))
    return arguments
  }

  private static func trimmedMessage(_ message: String?) -> String? {
    guard let value = message?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else { return nil }
    return value
  }

  private static func objectID(from data: Data, repoRoot: String) throws -> GitObjectID {
    let value = String(decoding: data, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let objectID = try? GitObjectID(value) else {
      throw precommandError(
        repoRoot: repoRoot,
        diagnosticCode: "git_stash_plumbing_invalid",
        message: "Validated unstaged stash plumbing returned invalid object identity."
      )
    }
    return objectID
  }

  private static func classifiedPrecommandError(
    _ result: GitCommandResult,
    repoRoot: String
  ) -> GitContractError {
    if result.outcomeUncertain {
      return GitErrorClassifier.uncertainOutcome(repoRoot: repoRoot, family: .stash)
    }
    if result.cancelled {
      return precommandError(
        repoRoot: repoRoot, code: .cancelled,
        diagnosticCode: "git_stash_preflight_cancelled",
        message: "Validated unstaged stash preparation was cancelled.")
    }
    if result.timedOut {
      return precommandError(
        repoRoot: repoRoot, code: .timeout,
        diagnosticCode: "git_stash_preflight_timeout",
        message: "Validated unstaged stash preparation timed out.")
    }
    if !result.didStart || result.exitCode == 127 {
      return precommandError(
        repoRoot: repoRoot, code: .gitUnavailable,
        diagnosticCode: "git_unavailable",
        message: "Local Git executable is unavailable.")
    }
    if result.stdoutTruncated {
      return precommandError(
        repoRoot: repoRoot,
        diagnosticCode: "git_stash_preflight_output_bound",
        message: "Validated unstaged stash preparation exceeded its output bound.")
    }
    return precommandError(
      repoRoot: repoRoot,
      diagnosticCode: "git_stash_preflight_failed",
      message: "Validated unstaged stash preparation failed."
    )
  }

  private static func startedError(
    _ result: GitCommandResult,
    repoRoot: String
  ) -> GitContractError {
    let precommand = classifiedPrecommandError(result, repoRoot: repoRoot)
    return GitContractError(
      code: precommand.code,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: precommand.diagnosticCode,
      retrySuitability: .notRetryable,
      message: precommand.message,
      redactedCommandSummary: result.commandSummary
    )
  }

  private static func precommandError(
    repoRoot: String,
    code: GitErrorCode = .commandFailed,
    diagnosticCode: String,
    message: String
  ) -> GitContractError {
    GitContractError(
      code: code,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: diagnosticCode,
      retrySuitability: .notRetryable,
      message: message,
      redactedCommandSummary: nil
    )
  }

  private static func authorizationStale(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: "git_stash_authorization_stale",
      retrySuitability: .retryAfterUserAction,
      message: "The followed repository changed before Git could start."
    )
  }
}

private struct StashTopology {
  let head: GitObjectID
  let indexCommit: GitObjectID
  let worktreeTree: GitObjectID
  let indexTree: GitObjectID
}
