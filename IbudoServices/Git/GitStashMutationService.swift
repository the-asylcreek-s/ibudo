import Foundation
import IbudoCore

public struct GitStashCreateRequest: Sendable, Equatable {
  public let repoRoot: String
  public let target: GitStashCreateTarget
  public let message: String?
  public let operationID: GitOperationID
  public let requestID: GitRequestID

  public init(
    repoRoot: String,
    target: GitStashCreateTarget,
    message: String? = nil,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) {
    self.repoRoot = repoRoot
    self.target = target
    self.message = message
    self.operationID = operationID
    self.requestID = requestID ?? GitRequestID(operationID.rawValue)
  }
}

public struct GitStashActionRequest: Sendable, Equatable {
  public let repoRoot: String
  public let action: GitStashActionKind
  public let selector: String
  public let objectID: GitObjectID
  public let operationID: GitOperationID
  public let requestID: GitRequestID

  public init(
    repoRoot: String,
    action: GitStashActionKind,
    selector: String,
    objectID: GitObjectID,
    operationID: GitOperationID,
    requestID: GitRequestID? = nil
  ) {
    self.repoRoot = repoRoot
    self.action = action
    self.selector = selector
    self.objectID = objectID
    self.operationID = operationID
    self.requestID = requestID ?? GitRequestID(operationID.rawValue)
  }
}

public struct GitStashPreflightObservation: Sendable, Equatable {
  public let workingTree: GitWorkingTreeSnapshot
  public let supportState: GitWorkingTreeSupportState
  public let stateGeneration: Int

  public init(
    workingTree: GitWorkingTreeSnapshot,
    supportState: GitWorkingTreeSupportState,
    stateGeneration: Int
  ) {
    self.workingTree = workingTree
    self.supportState = supportState
    self.stateGeneration = stateGeneration
  }
}

public struct GitStashActionPreflight: Sendable, Equatable {
  public let requiresConfirmation: Bool
  public let confirmationID: GitStashConfirmationID?
  public let stateGeneration: Int

  public init(
    requiresConfirmation: Bool,
    confirmationID: GitStashConfirmationID?,
    stateGeneration: Int
  ) {
    self.requiresConfirmation = requiresConfirmation
    self.confirmationID = confirmationID
    self.stateGeneration = stateGeneration
  }
}

public protocol GitStashPreflightObserving: Sendable {
  func observe(repoRoot: String, requestID: GitRequestID) async throws
    -> GitStashPreflightObservation
}

public protocol GitStashObjectResolving: Sendable {
  func resolve(repoRoot: String, selector: String, requestID: GitRequestID) async throws
    -> GitObjectID
}

public enum GitStashMutationResult: Sendable, Equatable {
  case refused(GitContractError)
  case commandStarted(
    GitCommandStartedDisposition,
    refreshDomains: Set<GitOperationRefreshDomain>
  )

  case possiblyDispatched(
    GitCommandStartedDisposition,
    refreshDomains: Set<GitOperationRefreshDomain>
  )

  public var mayHaveMutated: Bool {
    if case .refused = self { return false }
    return true
  }

  public var commandStarted: Bool {
    if case .commandStarted = self { return true }
    return false
  }

  public var refreshDomains: Set<GitOperationRefreshDomain> {
    switch self {
    case .refused:
      []
    case .commandStarted(_, let refreshDomains), .possiblyDispatched(_, let refreshDomains):
      refreshDomains
    }
  }
}

public final class GitStashMutationService: @unchecked Sendable {
  private static let refreshDomains: Set<GitOperationRefreshDomain> = [
    .branch, .status, .stash,
  ]

  private let commandRunner: any GitCommandRunning
  private let operationQueue: GitOperationQueue
  private let preflightObserver: any GitStashPreflightObserving
  private let objectResolver: any GitStashObjectResolving
  private let confirmationAuthority = GitStashConfirmationAuthorityStore()
  private let diagnostics: GitDiagnostics?
  private let timeout: TimeInterval

  public init(
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    operationQueue: GitOperationQueue,
    preflightObserver: (any GitStashPreflightObserving)? = nil,
    objectResolver: (any GitStashObjectResolving)? = nil,
    diagnostics: GitDiagnostics? = nil,
    timeout: TimeInterval = 10
  ) {
    self.commandRunner = commandRunner
    self.operationQueue = operationQueue
    self.preflightObserver =
      preflightObserver
      ?? GitCommandStashPreflightObserver(commandRunner: commandRunner, timeout: timeout)
    self.objectResolver =
      objectResolver
      ?? GitCapturedStashObjectResolver(commandRunner: commandRunner, timeout: timeout)
    self.diagnostics = diagnostics
    self.timeout = timeout
  }

  public func prepare(_ request: GitStashActionRequest) async throws
    -> GitStashActionPreflight
  {
    let request = request.withRepoRoot(try validatedRepoRoot(request.repoRoot))
    let observation = try await preflightObserver.observe(
      repoRoot: request.repoRoot, requestID: request.requestID)
    try await validateObject(request)
    let requiresConfirmation =
      request.action == .drop || observation.workingTree.isDirtyForStashMutation
    guard requiresConfirmation else {
      return GitStashActionPreflight(
        requiresConfirmation: false,
        confirmationID: nil,
        stateGeneration: observation.stateGeneration
      )
    }

    let id = GitStashConfirmationID(rawValue: UUID().uuidString)
    let binding = confirmationBinding(request: request, observation: observation)
    guard await confirmationAuthority.issue(id, binding: binding) else {
      throw Self.refusal(
        repoRoot: request.repoRoot,
        code: "git_stash_confirmation_unavailable",
        message: "Stash confirmation could not be issued."
      )
    }
    return GitStashActionPreflight(
      requiresConfirmation: true,
      confirmationID: id,
      stateGeneration: observation.stateGeneration
    )
  }

  public func create(
    _ request: GitStashCreateRequest,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitStashMutationResult {
    do {
      let request = request.withRepoRoot(try validatedRepoRoot(request.repoRoot))
      let operationRequest = operationRequest(
        repoRoot: request.repoRoot,
        operationID: request.operationID,
        requestID: request.requestID
      )
      let completion = try await operationQueue.enqueue(operationRequest) {
        [commandRunner, preflightObserver, diagnostics, timeout] context in
        let observation = try await preflightObserver.observe(
          repoRoot: context.request.repoRoot,
          requestID: request.requestID
        )
        try Self.validateAvailability(
          target: request.target,
          observation: observation,
          repoRoot: context.request.repoRoot
        )
        try await Self.validateAuthorization(
          authorization,
          repoRoot: context.request.repoRoot
        )
        if request.target == .validatedUnstaged {
          return try await GitValidatedUnstagedStashCreator(
            commandRunner: commandRunner,
            diagnostics: diagnostics,
            timeout: timeout
          ).create(
            repoRoot: context.request.repoRoot,
            message: request.message,
            requestID: request.requestID,
            authorization: authorization
          )
        }
        let result = await commandRunner.run(
          GitCommandRequest(
            repoRoot: context.request.repoRoot, repositoryID: commandRunner.repositoryID(forRoot: context.request.repoRoot),
            arguments: try Self.createArguments(
              target: request.target,
              message: request.message,
              workingTree: observation.workingTree
            ),
            timeout: timeout,
            requestID: request.requestID
          ))
        return try Self.commandCompletion(
          result: result,
          repoRoot: context.request.repoRoot,
          diagnostics: diagnostics
        )
      }
      return Self.result(from: completion)
    } catch let error as GitContractError {
      return .refused(error)
    } catch {
      return .refused(
        Self.refusal(
          repoRoot: request.repoRoot,
          code: "git_stash_preflight_failed",
          message: "Stash creation preflight failed."
        ))
    }
  }

  public func perform(
    _ request: GitStashActionRequest,
    confirmationID: GitStashConfirmationID? = nil,
    authorization: @escaping @Sendable () async -> Bool = { true }
  ) async -> GitStashMutationResult {
    do {
      let request = request.withRepoRoot(try validatedRepoRoot(request.repoRoot))
      if confirmationID == nil {
        if request.action == .drop {
          return .refused(Self.confirmationRequired(repoRoot: request.repoRoot))
        }
        let observation = try await preflightObserver.observe(
          repoRoot: request.repoRoot,
          requestID: request.requestID
        )
        if observation.workingTree.isDirtyForStashMutation {
          return .refused(Self.confirmationRequired(repoRoot: request.repoRoot))
        }
      }
      let operationRequest = operationRequest(
        repoRoot: request.repoRoot,
        operationID: request.operationID,
        requestID: request.requestID
      )
      let completion = try await operationQueue.enqueue(operationRequest) {
        [
          commandRunner, preflightObserver, objectResolver, confirmationAuthority,
          diagnostics, timeout,
        ] context in
        let observation = try await preflightObserver.observe(
          repoRoot: context.request.repoRoot,
          requestID: request.requestID
        )
        let resolved = try await Self.resolveObject(
          using: objectResolver,
          request: request
        )
        guard resolved == request.objectID else {
          throw Self.refusal(
            repoRoot: context.request.repoRoot,
            code: "git_stash_selector_stale",
            message: "The selected stash no longer matches the presented stash."
          )
        }
        let requiresConfirmation =
          request.action == .drop || observation.workingTree.isDirtyForStashMutation
        if let confirmationID {
          do {
            try await Self.validateAuthorization(
              authorization,
              repoRoot: context.request.repoRoot
            )
          } catch {
            _ = await confirmationAuthority.revoke(confirmationID)
            throw error
          }
          let decision = await confirmationAuthority.consume(
            confirmationID,
            matching: Self.confirmationBinding(request: request, observation: observation,
      repositoryID: commandRunner.repositoryID(forRoot: request.repoRoot))
          )
          try Self.validateConfirmation(decision, repoRoot: context.request.repoRoot)
        } else if requiresConfirmation {
          throw Self.confirmationRequired(repoRoot: context.request.repoRoot)
        }
        try await Self.validateAuthorization(
          authorization,
          repoRoot: context.request.repoRoot
        )

        let result = await commandRunner.run(
          GitCommandRequest(
            repoRoot: context.request.repoRoot, repositoryID: commandRunner.repositoryID(forRoot: context.request.repoRoot),
            arguments: Self.actionArguments(action: request.action, selector: request.selector),
            environmentOverrides: ["LC_ALL": "C"],
            timeout: timeout,
            requestID: request.requestID
          ))
        return try Self.commandCompletion(
          result: result,
          repoRoot: context.request.repoRoot,
          diagnostics: diagnostics
        )
      }
      return Self.result(from: completion)
    } catch let error as GitContractError {
      return .refused(error)
    } catch {
      return .refused(
        Self.refusal(
          repoRoot: request.repoRoot,
          code: "git_stash_preflight_failed",
          message: "Stash mutation preflight failed."
        ))
    }
  }

  @discardableResult
  public func cancelConfirmation(_ id: GitStashConfirmationID) async -> Bool {
    await confirmationAuthority.revoke(id)
  }

  public func confirmationAuthorityCounts() async -> (issued: Int, consumed: Int) {
    await confirmationAuthority.counts()
  }

  private func validateObject(_ request: GitStashActionRequest) async throws {
    let resolved = try await Self.resolveObject(using: objectResolver, request: request)
    guard resolved == request.objectID else {
      throw Self.refusal(
        repoRoot: request.repoRoot,
        code: "git_stash_selector_stale",
        message: "The selected stash no longer matches the presented stash."
      )
    }
  }

  private static func resolveObject(
    using resolver: any GitStashObjectResolving,
    request: GitStashActionRequest
  ) async throws -> GitObjectID {
    do {
      return try await resolver.resolve(
        repoRoot: request.repoRoot,
        selector: request.selector,
        requestID: request.requestID
      )
    } catch let error as GitContractError {
      throw error
    } catch let error as GitCapturedDiffError {
      let classification: (GitErrorCode, String, String)
      switch error {
      case .cancelled:
        classification = (
          .cancelled, "git_stash_selector_cancelled", "Stash selection preflight was cancelled."
        )
      case .timeout:
        classification = (
          .timeout, "git_stash_selector_timeout", "Stash selection preflight timed out."
        )
      case .gitUnavailable:
        classification = (
          .gitUnavailable, "git_unavailable", "Local Git executable is unavailable."
        )
      case .outputBound:
        classification = (
          .commandFailed, "git_stash_selector_output_bound",
          "Stash selection preflight exceeded its output bound."
        )
      case .objectUnavailable:
        classification = (
          .commandFailed, "git_stash_selector_stale",
          "The selected stash is no longer available."
        )
      case .commandFailure, .parseFailure, .invalidFileRail:
        classification = (
          .commandFailed, "git_stash_selector_failed", "Stash selection preflight failed."
        )
      }
      throw refusal(
        repoRoot: request.repoRoot,
        errorCode: classification.0,
        code: classification.1,
        message: classification.2
      )
    } catch {
      throw refusal(
        repoRoot: request.repoRoot,
        code: "git_stash_selector_failed",
        message: "Stash selection preflight failed."
      )
    }
  }

  private func confirmationBinding(
    request: GitStashActionRequest,
    observation: GitStashPreflightObservation
  ) -> GitStashConfirmationBinding {
    Self.confirmationBinding(request: request, observation: observation,
      repositoryID: commandRunner.repositoryID(forRoot: request.repoRoot))
  }

  private static func confirmationBinding(
    request: GitStashActionRequest,
    observation: GitStashPreflightObservation,
    repositoryID: GitRepositoryID
  ) -> GitStashConfirmationBinding {
    GitStashConfirmationBinding(
      repositoryID: repositoryID,
      action: request.action,
      stashObjectID: request.objectID,
      stateGeneration: observation.stateGeneration
    )
  }

  private func operationRequest(
    repoRoot: String,
    operationID: GitOperationID,
    requestID: GitRequestID
  ) -> GitOperationRequest {
    GitOperationRequest(
      operationID: operationID,
      family: .stash,
      repoRoot: repoRoot,
      repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
      requestID: requestID,
      retrySuitability: .notRetryable
    )
  }

  private static func createArguments(
    target: GitStashCreateTarget,
    message: String?,
    workingTree: GitWorkingTreeSnapshot
  ) throws -> [String] {
    var arguments = ["stash", "push"]
    switch target {
    case .tracked:
      break
    case .trackedKeepingIndex:
      arguments.append("--keep-index")
    case .includeUntracked:
      arguments.append("--include-untracked")
    case .staged:
      arguments.append("--staged")
    case .validatedUnstaged:
      break
    }
    if let message = message?.trimmingCharacters(in: .whitespacesAndNewlines),
      !message.isEmpty
    {
      arguments += ["--message", message]
    }
    return arguments
  }

  private static func actionArguments(action: GitStashActionKind, selector: String) -> [String] {
    switch action {
    case .apply:
      ["stash", "apply", selector]
    case .pop:
      ["stash", "pop", selector]
    case .drop:
      ["stash", "drop", selector]
    }
  }

  private static func validateAvailability(
    target: GitStashCreateTarget,
    observation: GitStashPreflightObservation,
    repoRoot: String
  ) throws {
    switch GitStashCreateTargetPolicy.availability(
      of: target,
      in: observation.workingTree,
      supportState: observation.supportState
    ) {
    case .available:
      return
    case .unavailable(let reason):
      throw refusal(
        repoRoot: repoRoot,
        code: "git_stash_target_\(reason.rawValue)",
        message: "The selected stash target is unavailable for current repository state."
      )
    }
  }

  private static func validateConfirmation(
    _ decision: GitStashConfirmationDecision,
    repoRoot: String
  ) throws {
    guard decision == .authorized else {
      let suffix: String
      switch decision {
      case .missing:
        suffix = "required"
      case .mismatched:
        suffix = "stale"
      case .replayed:
        suffix = "replayed"
      case .authorized:
        return
      }
      throw refusal(
        repoRoot: repoRoot,
        code: "git_stash_confirmation_\(suffix)",
        message: "Stash confirmation is not valid for current repository state."
      )
    }
  }

  private static func confirmationRequired(repoRoot: String) -> GitContractError {
    refusal(
      repoRoot: repoRoot,
      code: "git_stash_confirmation_required",
      message: "Current repository state requires stash confirmation."
    )
  }

  private static func validateAuthorization(
    _ authorization: @Sendable () async -> Bool,
    repoRoot: String
  ) async throws {
    guard await authorization() else {
      throw refusal(
        repoRoot: repoRoot,
        code: "git_stash_authorization_stale",
        message: "The followed repository changed before Git could start."
      )
    }
  }

  private static func commandCompletion(
    result: GitCommandResult,
    repoRoot: String,
    diagnostics: GitDiagnostics?
  ) throws -> GitOperationCompletion {
    if !result.didStart && !result.outcomeUncertain {
      let error = commandError(result, repoRoot: repoRoot)
      diagnostics?.recordCommandFailure(error)
      throw error
    }
    let disposition: GitCommandStartedDisposition
    if result.succeeded {
      disposition = .succeeded
    } else {
      let error = commandError(result, repoRoot: repoRoot)
      diagnostics?.recordCommandFailure(error)
      disposition = .failed(error)
    }
    return GitOperationCompletion(
      refreshDomains: refreshDomains,
      commandStartedDisposition: disposition,
      commandStartObserved: result.didStart, outcomeUncertain: result.outcomeUncertain
    )
  }

  private static func result(from completion: GitOperationCompletion) -> GitStashMutationResult {
    guard let disposition = completion.commandStartedDisposition else {
      return .refused(
        refusal(
          repoRoot: nil,
          code: "git_stash_command_not_started",
          message: "Stash command did not start."
        ))
    }
    if completion.outcomeUncertain, completion.commandStartObserved == false {
      return .possiblyDispatched(disposition, refreshDomains: completion.refreshDomains)
    }
    return .commandStarted(disposition, refreshDomains: completion.refreshDomains)
  }

  private func validatedRepoRoot(_ repoRoot: String) throws -> String {
    guard !repoRoot.isEmpty, (repoRoot as NSString).isAbsolutePath else {
      throw Self.refusal(
        repoRoot: nil,
        code: "git_repo_root_invalid",
        message: "Git stash mutation requires an absolute repository root."
      )
    }
    return commandRunner.repositoryID(forRoot: repoRoot).root
  }

  private static func commandError(
    _ result: GitCommandResult,
    repoRoot: String
  ) -> GitContractError {
    let code: GitErrorCode
    let diagnosticCode: String
    if result.outcomeUncertain {
      return GitErrorClassifier.uncertainOutcome(repoRoot: repoRoot, family: .stash)
    }
    if result.cancelled {
      code = .cancelled
      diagnosticCode = "git_stash_cancelled"
    } else if result.timedOut {
      code = .timeout
      diagnosticCode = "git_stash_timeout"
    } else if result.exitCode == 127 {
      code = .gitUnavailable
      diagnosticCode = "git_unavailable"
    } else if String(decoding: result.stdout, as: UTF8.self).contains("CONFLICT (") {
      code = .commandFailed
      diagnosticCode = "git_stash_conflicts"
    } else {
      code = .commandFailed
      diagnosticCode = "git_stash_failed"
    }
    let message: String
    switch code {
    case .cancelled:
      message = "Git stash mutation was cancelled."
    case .timeout:
      message = "Git stash mutation timed out."
    case .gitUnavailable:
      message = "Local Git executable is unavailable."
    default:
      let reason = result.stderrPreview.trimmingCharacters(in: .whitespacesAndNewlines)
      message =
        diagnosticCode == "git_stash_conflicts"
        ? "Applied with conflicts. The stash was kept."
        : reason.isEmpty
          ? "Git stash mutation failed." : GitDiagnosticText.domainMessage(reason)
    }
    return GitContractError(
      code: code,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: diagnosticCode,
      retrySuitability: .notRetryable,
      message: message,
      redactedCommandSummary: result.commandSummary
    )
  }

  private static func refusal(
    repoRoot: String?,
    errorCode: GitErrorCode = .commandFailed,
    code: String,
    message: String
  ) -> GitContractError {
    GitContractError(
      code: errorCode,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: code,
      retrySuitability: .notRetryable,
      message: GitDiagnosticText.domainMessage(message),
      redactedCommandSummary: nil
    )
  }
}

extension GitStashCreateRequest {
  fileprivate func withRepoRoot(_ repoRoot: String) -> GitStashCreateRequest {
    GitStashCreateRequest(
      repoRoot: repoRoot,
      target: target,
      message: message,
      operationID: operationID,
      requestID: requestID
    )
  }
}

extension GitStashActionRequest {
  fileprivate func withRepoRoot(_ repoRoot: String) -> GitStashActionRequest {
    GitStashActionRequest(
      repoRoot: repoRoot,
      action: action,
      selector: selector,
      objectID: objectID,
      operationID: operationID,
      requestID: requestID
    )
  }
}

private actor GitStashConfirmationAuthorityStore {
  private var authority = GitStashConfirmationAuthority()

  func issue(
    _ id: GitStashConfirmationID,
    binding: GitStashConfirmationBinding
  ) -> Bool {
    authority.issue(id, binding: binding)
  }

  func consume(
    _ id: GitStashConfirmationID,
    matching binding: GitStashConfirmationBinding
  ) -> GitStashConfirmationDecision {
    authority.consume(id, matching: binding)
  }

  func revoke(_ id: GitStashConfirmationID) -> Bool {
    authority.revoke(id)
  }

  func counts() -> (issued: Int, consumed: Int) {
    (authority.issuedCount, authority.consumedCount)
  }
}

private struct GitCapturedStashObjectResolver: GitStashObjectResolving {
  let service: GitCapturedDiffService

  init(commandRunner: any GitCommandRunning, timeout: TimeInterval) {
    service = GitCapturedDiffService(commandRunner: commandRunner, timeout: timeout)
  }

  func resolve(repoRoot: String, selector: String, requestID: GitRequestID) async throws
    -> GitObjectID
  {
    try await service.resolveStashObjectID(
      repoRoot: repoRoot,
      selector: selector,
      requestID: requestID
    )
  }
}

private struct GitCommandStashPreflightObserver: GitStashPreflightObserving {
  private static let diffLimit = 4_194_304
  private static let untrackedPathCountLimit = 4_096
  private static let untrackedPathBytesLimit = 262_144

  let commandRunner: any GitCommandRunning
  let timeout: TimeInterval

  func observe(repoRoot: String, requestID: GitRequestID) async throws
    -> GitStashPreflightObservation
  {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: [
          "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all",
          "--ignored=matching",
        ],
        timeout: timeout,
        requestID: requestID
      ))
    guard result.succeeded, !result.stdoutTruncated else {
      throw Self.classifiedReadError(result, repoRoot: repoRoot)
    }
    let parsed = GitStatusParser.parseStatus(result.stdout, repoRoot: repoRoot)
    switch parsed {
    case .success(let snapshot):
      let fingerprint = try await dirtyStateFingerprint(
        repoRoot: repoRoot,
        requestID: requestID,
        status: result.stdout,
        workingTree: snapshot.workingTree
      )
      return GitStashPreflightObservation(
        workingTree: snapshot.workingTree,
        supportState: .supported,
        stateGeneration: fingerprint
      )
    case .failure(let error):
      throw error
    }
  }

  private func dirtyStateFingerprint(
    repoRoot: String,
    requestID: GitRequestID,
    status: Data,
    workingTree: GitWorkingTreeSnapshot
  ) async throws -> Int {
    let unstaged = try await readFingerprintComponent(
      repoRoot: repoRoot,
      requestID: requestID,
      arguments: [
        "diff", "--binary", "--full-index", "--no-ext-diff", "--no-textconv", "--",
      ],
      stdoutLimit: Self.diffLimit
    )
    let staged = try await readFingerprintComponent(
      repoRoot: repoRoot,
      requestID: requestID,
      arguments: [
        "diff", "--cached", "--binary", "--full-index", "--no-ext-diff", "--no-textconv", "--",
      ],
      stdoutLimit: Self.diffLimit
    )
    let untracked = try await untrackedFingerprint(
      repoRoot: repoRoot,
      requestID: requestID,
      workingTree: workingTree
    )
    return Self.generation(for: [status, unstaged, staged, untracked])
  }

  private func untrackedFingerprint(
    repoRoot: String,
    requestID: GitRequestID,
    workingTree: GitWorkingTreeSnapshot
  ) async throws -> Data {
    let paths = workingTree.changedFiles.compactMap { file -> String? in
      guard file.status == .untracked || file.unstagedState == .untracked else {
        return nil
      }
      return file.path
    }
    let byteCount = paths.reduce(0) { $0 + $1.utf8.count }
    guard
      paths.count <= Self.untrackedPathCountLimit,
      byteCount <= Self.untrackedPathBytesLimit
    else {
      throw Self.preflightBoundError(repoRoot: repoRoot)
    }
    guard !paths.isEmpty else { return Data() }
    return try await readFingerprintComponent(
      repoRoot: repoRoot,
      requestID: requestID,
      arguments: ["hash-object", "--no-filters", "--"] + paths,
      stdoutLimit: min(Self.untrackedPathBytesLimit, paths.count * 66)
    )
  }

  private func readFingerprintComponent(
    repoRoot: String,
    requestID: GitRequestID,
    arguments: [String],
    stdoutLimit: Int
  ) async throws -> Data {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: arguments,
        timeout: timeout,
        requestID: requestID,
        stdoutLimit: stdoutLimit
      ))
    guard result.succeeded, !result.stdoutTruncated else {
      throw Self.classifiedReadError(result, repoRoot: repoRoot)
    }
    return result.stdout
  }

  private static func generation(for components: [Data]) -> Int {
    var value: UInt64 = 14_695_981_039_346_656_037
    for component in components {
      for byte in component {
        value ^= UInt64(byte)
        value &*= 1_099_511_628_211
      }
      value ^= UInt64(component.count)
      value &*= 1_099_511_628_211
    }
    return Int(truncatingIfNeeded: value)
  }

  private static func preflightBoundError(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: "git_stash_preflight_bounded",
      retrySuitability: .notRetryable,
      message: "Current repository state exceeds the stash preflight bound.",
      redactedCommandSummary: nil
    )
  }

  private static func classifiedReadError(
    _ result: GitCommandResult,
    repoRoot: String
  ) -> GitContractError {
    let code: GitErrorCode
    let diagnosticCode: String
    let message: String
    if result.outcomeUncertain {
      return GitErrorClassifier.uncertainOutcome(repoRoot: repoRoot, family: .stash)
    }
    if result.cancelled {
      code = .cancelled
      diagnosticCode = "git_stash_preflight_cancelled"
      message = "Stash preflight was cancelled."
    } else if result.timedOut {
      code = .timeout
      diagnosticCode = "git_stash_preflight_timeout"
      message = "Stash preflight timed out."
    } else if !result.didStart || result.exitCode == 127 {
      code = .gitUnavailable
      diagnosticCode = "git_unavailable"
      message = "Local Git executable is unavailable."
    } else if result.stdoutTruncated {
      code = .commandFailed
      diagnosticCode = "git_stash_preflight_output_bound"
      message = "Stash preflight exceeded its output bound."
    } else {
      code = .commandFailed
      diagnosticCode = "git_stash_preflight_failed"
      message = "Current repository state could not be read."
    }
    return GitContractError(
      code: code,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: diagnosticCode,
      retrySuitability: .notRetryable,
      message: message,
      redactedCommandSummary: result.commandSummary
    )
  }
}
