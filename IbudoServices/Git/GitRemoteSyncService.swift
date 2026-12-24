import Foundation
import IbudoCore

public enum GitRemoteSyncReconciliationEvidence: Sendable, Equatable {
  case none
  case completed
}

public struct GitRemoteSyncServiceResult: Sendable, Equatable {
  public let commandStartDisposition: GitRemoteSyncCommandStartDisposition
  public let outcome: GitRemoteSyncOutcome
  public let diagnosticCode: String
  public let diagnosticMessage: String
  public let localRefreshEffect: GitRemoteSyncLocalRefreshEffect?
  public let gitHubRefreshEffect: GitRemoteSyncGitHubRefreshEffect
  public let reconciliationEvidence: GitRemoteSyncReconciliationEvidence

  public init(
    commandStartDisposition: GitRemoteSyncCommandStartDisposition,
    outcome: GitRemoteSyncOutcome,
    diagnosticCode: String,
    diagnosticMessage: String,
    localRefreshEffect: GitRemoteSyncLocalRefreshEffect?,
    gitHubRefreshEffect: GitRemoteSyncGitHubRefreshEffect = .none,
    reconciliationEvidence: GitRemoteSyncReconciliationEvidence = .none
  ) {
    self.commandStartDisposition = commandStartDisposition
    self.outcome = outcome
    self.diagnosticCode = diagnosticCode
    self.diagnosticMessage = diagnosticMessage
    self.localRefreshEffect = localRefreshEffect
    self.gitHubRefreshEffect = gitHubRefreshEffect
    self.reconciliationEvidence = reconciliationEvidence
  }
}

public protocol GitPullContinuationObserving: Sendable {
  func observePullContinuation(
    repoRoot: String, requestID: GitRequestID
  ) async throws -> GitPullContinuationObservation
}

extension GitRemoteSyncAuthorityService: GitPullContinuationObserving {}

public actor GitRemoteSyncService {
  public typealias ContextGeneration = @Sendable (GitRepositoryID) async -> Int?
  public typealias ExecutionContextMatches =
    @Sendable (GitRemoteSyncExecutionContext, GitRepositoryID) async -> Bool

  private let commandRunner: GitCommandRunning
  private let operationQueue: GitOperationQueue
  private let authorityAcquirer: GitRemoteSyncAuthorityAcquiring
  private let pullContinuationObserver: GitPullContinuationObserving?
  private let contextGeneration: ContextGeneration
  private let executionContextMatches: ExecutionContextMatches?
  private let networkTimeout: TimeInterval

  public init(
    commandRunner: GitCommandRunning = GitProcessCommandRunner(),
    operationQueue: GitOperationQueue,
    authorityAcquirer: GitRemoteSyncAuthorityAcquiring,
    pullContinuationObserver: GitPullContinuationObserving? = nil,
    contextGeneration: @escaping ContextGeneration,
    executionContextMatches: ExecutionContextMatches? = nil,
    networkTimeout: TimeInterval = 120
  ) {
    self.commandRunner = commandRunner
    self.operationQueue = operationQueue
    self.authorityAcquirer = authorityAcquirer
    self.pullContinuationObserver =
      pullContinuationObserver
      ?? authorityAcquirer as? GitPullContinuationObserving
    self.contextGeneration = contextGeneration
    self.executionContextMatches = executionContextMatches
    self.networkTimeout = networkTimeout
  }

  public func execute(
    action: GitRemoteSyncAction,
    capturedAuthority: GitRemoteSyncAuthority,
    operationID: GitOperationID,
    requestID: GitRequestID,
    executionContext: GitRemoteSyncExecutionContext? = nil,
    lifecycleObserver: GitRemoteSyncLifecycleObserver? = nil
  ) async -> GitRemoteSyncServiceResult {
    let lifecycle = GitRemoteSyncLifecycle(observer: lifecycleObserver)
    let startedAt = Date()
    let result = await executeOperation(
      action: action, capturedAuthority: capturedAuthority, operationID: operationID,
      requestID: requestID, executionContext: executionContext, lifecycle: lifecycle)
    lifecycle.emit(.operationCompleted, since: startedAt, result: result)
    return result
  }

  private func executeOperation(
    action: GitRemoteSyncAction,
    capturedAuthority: GitRemoteSyncAuthority,
    operationID: GitOperationID,
    requestID: GitRequestID,
    executionContext: GitRemoteSyncExecutionContext?,
    lifecycle: GitRemoteSyncLifecycle
  ) async -> GitRemoteSyncServiceResult {
    guard capturedAuthority.repositoryID == commandRunner.repositoryID(forRoot: capturedAuthority.repositoryID.root),
      commandRunner.boundRepositoryID == nil || commandRunner.boundRepositoryID == capturedAuthority.repositoryID
    else {
      return Self.notStarted(
        outcome: .stale, code: "git_remote_sync_repository_mismatch",
        message: "The captured repository does not match this service binding.")
    }
    let resultBox = GitRemoteSyncResultBox()
    let request = GitOperationRequest(
      operationID: operationID, family: .remote,
      repoRoot: capturedAuthority.repositoryID.root, repositoryID: capturedAuthority.repositoryID, requestID: requestID,
      retrySuitability: .notRetryable)
    do {
      _ = try await operationQueue.enqueue(request) { [self] operation in
        let result = await executeQueued(
          action: action, captured: capturedAuthority,
          executionContext: executionContext,
          repoRoot: operation.request.repoRoot, requestID: requestID, lifecycle: lifecycle)
        await resultBox.store(result)
        return GitOperationCompletion(
          refreshDomains: Self.refreshDomains(result.localRefreshEffect),
          commandStartedDisposition: Self.queueDisposition(result))
      }
      return await resultBox.value
        ?? Self.notStarted(
          outcome: .stale, code: "git_remote_sync_result_missing",
          message: "The Git network operation result is unavailable.")
    } catch let error as GitContractError {
      if let result = await resultBox.value { return result }
      let cancelled = error.diagnosticCode == "git_operation_cancelled"
      return Self.notStarted(
        outcome: cancelled ? .cancelled : .notApplied(.rejected),
        code: cancelled ? "git_remote_sync_cancelled" : error.diagnosticCode,
        message: cancelled
          ? "The Git network operation was cancelled before it started."
          : "The Git network operation could not enter the repository queue.")
    } catch {
      if let result = await resultBox.value { return result }
      return Self.notStarted(
        outcome: .cancelled, code: "git_remote_sync_cancelled",
        message: "The Git network operation was cancelled before it started.")
    }
  }

  private func executeQueued(
    action: GitRemoteSyncAction,
    captured: GitRemoteSyncAuthority,
    executionContext: GitRemoteSyncExecutionContext?,
    repoRoot: String,
    requestID: GitRequestID,
    lifecycle: GitRemoteSyncLifecycle
  ) async -> GitRemoteSyncServiceResult {
    let preflightStartedAt = Date()
    lifecycle.emit(.preflightStarted, since: preflightStartedAt)
    func rejected(_ result: GitRemoteSyncServiceResult) -> GitRemoteSyncServiceResult {
      lifecycle.emit(.preflightRejected, since: preflightStartedAt, result: result)
      return result
    }
    guard !Task.isCancelled else {
      return rejected(
        Self.notStarted(
          outcome: .cancelled, code: "git_remote_sync_cancelled",
          message: "The Git network operation was cancelled before it started."))
    }
    let observed = await liveAuthority(
      captured: captured, executionContext: executionContext,
      repoRoot: repoRoot, requestID: requestID)
    if case .unreadable = observed {
      return rejected(
        Self.notStarted(
          outcome: .notApplied(.rejected), code: Self.unreadableCode,
          message: Self.unreadableMessage))
    }
    guard case .read(let live) = observed,
      Self.matchesInitialAuthority(captured: captured, live: live, action: action)
    else {
      return rejected(
        Self.notStarted(
          outcome: .stale, code: "git_remote_sync_stale",
          message: "Repository or branch authority changed before the network operation started."))
    }
    guard !Task.isCancelled else {
      return rejected(
        Self.notStarted(
          outcome: .cancelled, code: "git_remote_sync_cancelled",
          message: "The Git network operation was cancelled before it started."))
    }
    // Fetching every remote names no single remote, so it has no operands.
    if case .fetchAll = action {
      guard !live.configuredRemoteNames.isEmpty else {
        return rejected(
          Self.notStarted(
            outcome: .notApplied(.rejected), code: "git_remote_sync_authority_invalid",
            message: "No configured remote is available to fetch."))
      }
      lifecycle.emit(.preflightCompleted, since: preflightStartedAt)
      return await executeFetch(
        action: action, arguments: ["fetch", "--all"],
        repoRoot: repoRoot, requestID: requestID, lifecycle: lifecycle)
    }
    guard let operands = Self.operands(action: action, authority: live) else {
      return rejected(
        Self.notStarted(
          outcome: .notApplied(.rejected), code: "git_remote_sync_authority_invalid",
          message: "The exact configured remote and branch authority is unavailable."))
    }
    if action.isPull, operands.remote.rawValue.hasPrefix("-") {
      return rejected(
        Self.notStarted(
          outcome: .notApplied(.rejected), code: "git_remote_pull_option_like_remote",
          message: "Rename the upstream remote or reconfigure this branch before pulling."))
    }

    lifecycle.emit(.preflightCompleted, since: preflightStartedAt)
    switch action {
    case .fetch:
      return await executeFetch(
        action: action, arguments: ["fetch", "--", operands.remote.rawValue],
        repoRoot: repoRoot, requestID: requestID, lifecycle: lifecycle)
    case .fetchPrune:
      return await executeFetch(
        action: action, arguments: ["fetch", "--prune", "--", operands.remote.rawValue],
        repoRoot: repoRoot, requestID: requestID, lifecycle: lifecycle)
    case .fetchAll:
      return Self.started(
        action: action, outcome: .unresolved, code: "git_remote_sync_action_invalid",
        message: "The Git network operation could not be classified.")
    case .pull, .pullMerge, .pullRebase:
      return await executePull(
        action: action, operands: operands, repoRoot: repoRoot, requestID: requestID,
        lifecycle: lifecycle)
    case .push, .publish:
      return await executePushLike(
        action: action, captured: captured, executionContext: executionContext,
        operands: operands,
        repoRoot: repoRoot, requestID: requestID, lifecycle: lifecycle)
    case .deleteRemoteBranch:
      return await executeDeleteRemoteBranch(
        action: action, captured: captured, executionContext: executionContext,
        operands: operands, repoRoot: repoRoot, requestID: requestID, lifecycle: lifecycle)
    }
  }

  private func executeFetch(
    action: GitRemoteSyncAction, arguments: [String], repoRoot: String, requestID: GitRequestID,
    lifecycle: GitRemoteSyncLifecycle
  ) async -> GitRemoteSyncServiceResult {
    let result = await runNetwork(
      repoRoot: repoRoot, requestID: requestID, arguments: arguments,
      command: .fetch, lifecycle: lifecycle)
    let classified = Self.classifySimple(result, action: action, successCode: "git_remote_fetch_succeeded")
    // `fetch --all` exits non-zero when any remote fails; the healthy ones were still fetched.
    guard case .fetchAll = action, classified.commandStartDisposition == .started,
      classified.outcome == .notApplied(.rejected) || classified.outcome == .authenticationRequired
    else { return classified }
    let reason = GitRemoteSyncParser.failureReason(result) ?? "Git gave no reason."
    let remotes = GitRemoteSyncParser.unfetchedRemotes(result).joined(separator: ", ")
    return Self.started(
      action: action, outcome: classified.outcome, code: "git_remote_fetch_all_partial",
      message: remotes.isEmpty ? reason : "Failed: \(remotes). \(reason)")
  }

  private func executePull(
    action: GitRemoteSyncAction, operands: GitRemoteSyncOperands, repoRoot: String,
    requestID: GitRequestID, lifecycle: GitRemoteSyncLifecycle
  ) async -> GitRemoteSyncServiceResult {
    guard let destination = operands.destination else {
      return Self.notStarted(
        outcome: .notApplied(.rejected), code: "git_remote_sync_authority_invalid",
        message: "The exact upstream ref is unavailable.")
    }
    let strategy: [String]
    switch action {
    case .pullMerge: strategy = ["--no-edit", "--no-rebase"]
    case .pullRebase: strategy = ["--rebase"]
    default: strategy = ["--no-edit"]
    }
    let result = await runNetwork(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["pull"] + strategy + [operands.remote.rawValue, destination.rawValue],
      command: .pull, lifecycle: lifecycle)
    guard result.didStart || result.outcomeUncertain else {
      return Self.classifySimple(
        result, action: action, successCode: "git_remote_pull_succeeded")
    }
    if result.outcomeUncertain {
      return Self.startedFromFailure(result, action: action, defaultCode: "git_remote_pull_unresolved")
    }
    guard let observer = pullContinuationObserver else {
      return Self.started(
        action: action, outcome: .unresolved,
        code: "git_remote_pull_evidence_unavailable",
        message: "Pull continuation and local operation evidence is unavailable.")
    }
    let continuation: GitPullContinuationObservation
    do {
      continuation = try await observePullContinuationCancellationShielded(
        observer: observer, repoRoot: repoRoot, requestID: requestID)
    } catch {
      return Self.started(
        action: action, outcome: .unresolved,
        code: "git_remote_pull_evidence_unavailable",
        message: "Pull continuation and local operation evidence could not be read.")
    }
    if continuation.needsUserAction {
      return Self.started(
        action: action, outcome: .needsUserAction,
        code: "git_remote_pull_needs_user_action",
        message: "Complete or abort the current merge or rebase in Git before continuing.")
    }
    return Self.classifySimple(
      result, action: action, successCode: "git_remote_pull_succeeded")
  }

  private func executePushLike(
    action: GitRemoteSyncAction,
    captured: GitRemoteSyncAuthority,
    executionContext: GitRemoteSyncExecutionContext?,
    operands: GitRemoteSyncOperands,
    repoRoot: String,
    requestID: GitRequestID,
    lifecycle: GitRemoteSyncLifecycle
  ) async -> GitRemoteSyncServiceResult {
    guard let source = operands.source, let destination = operands.destination,
      let localObjectID = captured.localObjectID
    else {
      return Self.notStarted(
        outcome: .notApplied(.rejected), code: "git_remote_sync_authority_invalid",
        message: "The exact local and remote refs are unavailable.")
    }
    let beforeResult = await runNetwork(
      repoRoot: repoRoot, requestID: requestID,
      arguments: Self.readbackArguments(remote: operands.remote, destination: destination),
      command: .observation, lifecycle: lifecycle)
    guard beforeResult.didStart || beforeResult.outcomeUncertain else {
      return Self.classifySimple(
        beforeResult, action: action, successCode: "git_remote_observation_succeeded")
    }
    let before = GitRemoteSyncParser.remoteRefObservation(
      result: beforeResult, action: action, expectedRef: destination)
    switch before {
    case .unreadable:
      return Self.classifyObservationFailure(beforeResult, action: action)
    case .absent where action == .push:
      return Self.started(
        action: action, outcome: .notApplied(.rejected),
        code: "git_remote_push_destination_absent",
        message:
          "Inspect the intended remote branch and upstream, then restore them explicitly outside this action before starting another operation."
      )
    case .absent, .present:
      break
    }

    let observed = await liveAuthority(
      captured: captured, executionContext: executionContext,
      repoRoot: repoRoot, requestID: requestID)
    if case .unreadable = observed {
      return Self.notStarted(
        outcome: .notApplied(.rejected), code: Self.unreadableCode,
        message: Self.unreadableMessage)
    }
    guard case .read(let live) = observed,
      Self.matchesPostObservationAuthority(
        captured: captured, live: live, action: action, remote: operands.remote)
    else {
      return Self.started(
        action: action, outcome: .stale, code: "git_remote_sync_stale_after_observation",
        message: "Repository or branch authority changed after remote observation.")
    }
    guard !Task.isCancelled else {
      return Self.started(
        action: action, outcome: .cancelled, code: "git_remote_sync_cancelled",
        message: "The Git network operation was cancelled after remote observation.")
    }

    let pushArguments: [String]
    switch action {
    case .push:
      pushArguments = [
        "push", "--porcelain", "--", operands.remote.rawValue,
        "\(source.rawValue):\(destination.rawValue)",
      ]
    case .publish:
      pushArguments = [
        "push", "--porcelain", "--set-upstream", "--", operands.remote.rawValue,
        "\(source.rawValue):\(destination.rawValue)",
      ]
    case .fetch, .fetchPrune, .fetchAll, .pull, .pullMerge, .pullRebase, .deleteRemoteBranch:
      return Self.started(
        action: action, outcome: .unresolved, code: "git_remote_sync_action_invalid",
        message: "The Git network operation could not be classified.")
    }
    let pushResult = await runNetwork(
      repoRoot: repoRoot, requestID: requestID, arguments: pushArguments,
      command: .push, lifecycle: lifecycle)
    let porcelain = GitRemoteSyncParser.pushPorcelain(
      pushResult.stdout, source: source, destination: destination)
    let reconciled: GitRemoteSyncServiceResult
    if !pushResult.outcomeUncertain, !pushResult.cancelled, !pushResult.timedOut, !pushResult.stdoutTruncated,
      let definitive = Self.classifyDefinitivePushPorcelain(
        action: action, porcelain: porcelain, process: pushResult)
    {
      reconciled = definitive
    } else {
      let reconciliationStartedAt = Date()
      lifecycle.emit(.reconciliationStarted, since: reconciliationStartedAt)
      let afterResult = await runCancellationShieldedReadback(
        repoRoot: repoRoot, requestID: requestID,
        arguments: Self.readbackArguments(remote: operands.remote, destination: destination),
        lifecycle: lifecycle)
      let after = GitRemoteSyncParser.remoteRefObservation(
        result: afterResult, action: action, expectedRef: destination)
      let classified = Self.reconcilePushLike(
        action: action, localObjectID: localObjectID,
        before: before, after: after, process: pushResult, porcelain: porcelain)
      reconciled = GitRemoteSyncServiceResult(
        commandStartDisposition: classified.commandStartDisposition,
        outcome: classified.outcome,
        diagnosticCode: classified.diagnosticCode,
        diagnosticMessage: classified.diagnosticMessage,
        localRefreshEffect: classified.localRefreshEffect,
        gitHubRefreshEffect: classified.gitHubRefreshEffect,
        reconciliationEvidence: .completed)
      lifecycle.emit(.reconciliationCompleted, since: reconciliationStartedAt, result: reconciled)
    }
    guard action.isPublish, reconciled.outcome == .succeeded else { return reconciled }
    guard
      let published = await repositoryAuthority(
        captured: captured, repoRoot: repoRoot, requestID: requestID),
      published.localFullRef == source,
      published.upstream?.remoteName == operands.remote,
      published.upstream?.remoteFullRef == destination
    else {
      return Self.started(
        action: action, outcome: .unresolved,
        code: "git_remote_publish_upstream_mismatch",
        message:
          "The remote branch was observed, but the exact local upstream binding is unresolved.",
        reconciliationEvidence: .completed,
        commandStartDisposition: reconciled.commandStartDisposition)
    }
    return reconciled
  }

  static let unreadableCode = "git_remote_sync_repository_unreadable"
  static let unreadableMessage =
    "The repository could not be read, or changed while Git was reading it. Nothing was sent."

  enum LiveAuthority {
    case read(GitRemoteSyncAuthority)
    /// The user has moved on, so the operation is dropped quietly.
    case superseded
    case unreadable
  }

  func liveAuthority(
    captured: GitRemoteSyncAuthority,
    executionContext: GitRemoteSyncExecutionContext?,
    repoRoot: String,
    requestID: GitRequestID
  ) async -> LiveAuthority {
    guard await matchesExecutionContext(executionContext, captured: captured)
    else { return .superseded }
    let authority = try? await authorityAcquirer.acquire(
      repoRoot: repoRoot, contextGeneration: captured.contextGeneration,
      requestID: requestID)
    guard await matchesExecutionContext(executionContext, captured: captured)
    else { return .superseded }
    if let authority { return .read(authority) }
    return Task.isCancelled ? .superseded : .unreadable
  }

  private func matchesExecutionContext(
    _ executionContext: GitRemoteSyncExecutionContext?,
    captured: GitRemoteSyncAuthority
  ) async -> Bool {
    if let executionContext, let executionContextMatches {
      return await executionContextMatches(executionContext, captured.repositoryID)
    }
    let generation = executionContext?.contextGeneration ?? captured.contextGeneration
    return await contextGeneration(captured.repositoryID) == generation
  }

  private func observePullContinuationCancellationShielded(
    observer: GitPullContinuationObserving,
    repoRoot: String,
    requestID: GitRequestID
  ) async throws -> GitPullContinuationObservation {
    let observation = Task {
      try await observer.observePullContinuation(repoRoot: repoRoot, requestID: requestID)
    }
    return try await observation.value
  }

  private func repositoryAuthority(
    captured: GitRemoteSyncAuthority,
    repoRoot: String,
    requestID: GitRequestID
  ) async -> GitRemoteSyncAuthority? {
    let authorityAcquirer = authorityAcquirer
    let contextGeneration = captured.contextGeneration
    let verification = Task {
      try? await authorityAcquirer.acquire(
        repoRoot: repoRoot, contextGeneration: contextGeneration, requestID: requestID)
    }
    return await verification.value
  }

  func runNetwork(
    repoRoot: String, requestID: GitRequestID, arguments: [String],
    command: GitRemoteSyncLifecycleEvent.Command, lifecycle: GitRemoteSyncLifecycle
  ) async -> GitCommandResult {
    let startedAt = Date()
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot), arguments: arguments, standardInput: .closed,
        timeout: networkTimeout, requestID: requestID,
        stdoutLimit: GitRemoteSyncParser.maximumOutputBytes,
        stderrLimit: GitRemoteSyncParser.maximumOutputBytes),
      onStart: { lifecycle.commandStarted(command) })
    lifecycle.commandCompleted(command, since: startedAt, result: result)
    return result
  }

  func runCancellationShieldedReadback(
    repoRoot: String, requestID: GitRequestID, arguments: [String],
    lifecycle: GitRemoteSyncLifecycle
  ) async -> GitCommandResult {
    let startedAt = Date()
    let commandRunner = commandRunner
    let request = GitCommandRequest(
      repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot), arguments: arguments, standardInput: .closed,
      timeout: networkTimeout, requestID: requestID,
      stdoutLimit: GitRemoteSyncParser.maximumOutputBytes,
      stderrLimit: GitRemoteSyncParser.maximumOutputBytes)
    let readback = Task {
      await commandRunner.run(request, onStart: { lifecycle.commandStarted(.readback) })
    }
    let result = await readback.value
    lifecycle.commandCompleted(.readback, since: startedAt, result: result)
    return result
  }
}

private actor GitRemoteSyncResultBox {
  private(set) var value: GitRemoteSyncServiceResult?
  func store(_ value: GitRemoteSyncServiceResult) { self.value = value }
}

struct GitRemoteSyncOperands: Sendable {
  let remote: GitRemoteName
  let source: GitFullRef?
  let destination: GitFullRef?
}

extension GitRemoteSyncAction {
  var isPublish: Bool {
    if case .publish = self { return true }
    return false
  }
}
