import Foundation
import IbudoCore

public struct GitHubCreateAuthorization: Equatable, Sendable {
  public let input: GitHubCreatePolicyInput
  public let liveHead: GitHubCreateHeadObservation
  public let publishPlan: GitHubCreatePublishPlan

  fileprivate init(
    input: GitHubCreatePolicyInput, liveHead: GitHubCreateHeadObservation,
    publishPlan: GitHubCreatePublishPlan
  ) {
    self.input = input
    self.liveHead = liveHead
    self.publishPlan = publishPlan
  }
}

public enum GitHubCreateFormDisposition: Equatable, Sendable {
  case clear
  case retain
}

public enum GitHubCreateExecutionFailure: Equatable, Sendable {
  case unavailable(GitHubCreateUnavailableReason)
  case operationExcluded
  case staleContext
  case pushFailed
  case createNotStarted
  /// The check before anything is sent could not read GitHub or the repository.
  case stateUnreadable
  case rejected(String)
  case metadataUpdateFailed(String)
  case persistenceFailed
  case ownerMetadataIncomplete(String?)
  /// GitHub's own reason for refusing.
  case ownerRefused(String)
  case ownerUpgradeRequired
  case ownerOperationExcluded
}

public struct GitHubCreateExecutionResult: Equatable, Sendable {
  public let outcome: GitHubMutationOutcome?
  public let failure: GitHubCreateExecutionFailure?
  public let pushSucceeded: Bool
  public let formDisposition: GitHubCreateFormDisposition
  public let terminationBlocked: Bool

  fileprivate init(
    outcome: GitHubMutationOutcome? = nil, failure: GitHubCreateExecutionFailure? = nil,
    pushSucceeded: Bool = false, formDisposition: GitHubCreateFormDisposition = .retain,
    terminationBlocked: Bool = false
  ) {
    self.outcome = outcome
    self.failure = failure
    self.pushSucceeded = pushSucceeded
    self.formDisposition = formDisposition
    self.terminationBlocked = terminationBlocked
  }
}

private struct GitHubCreateStateUnreadable: Error {}

public final class GitHubCreateService: @unchecked Sendable {
  public typealias ObserveLocal = @Sendable () async throws -> GitHubCreatePolicyInput
  public typealias ObserveHead =
    @Sendable (GitHubRepositoryID, String) async throws -> GitHubCreateHeadObservation
  public typealias RefreshApplied =
    @Sendable (GitHubCreateAuthorization) async -> Void
  public typealias ReadConsequence =
    @Sendable (GitHubCreateConsequenceIdentity) async throws -> Bool

  private let gitRunner: GitCommandRunning
  private let operationQueue: GitOperationQueue
  private let operationCoordinator: GitHubOperationCoordinator
  private let observeLocal: ObserveLocal
  private let observeHead: ObserveHead
  private let refreshApplied: RefreshApplied
  private let refreshLocalTruth: RefreshApplied
  private let readConsequence: ReadConsequence?
  private let githubService: GitHubService
  private let timeout: TimeInterval
  private let ownerMutation: GitHubOwnerMutationWorkflow?

  public init(
    executor: any GitHubHTTPExecuting, gitRunner: GitCommandRunning,
    operationQueue: GitOperationQueue, operationCoordinator: GitHubOperationCoordinator,
    observeLocal: @escaping ObserveLocal, observeHead: @escaping ObserveHead,
    readConsequence: ReadConsequence? = nil,
    refreshLocalTruth: @escaping RefreshApplied,
    refreshApplied: @escaping RefreshApplied, timeout: TimeInterval = 30,
    ownerMutation: GitHubOwnerMutationWorkflow? = nil
  ) {
    self.gitRunner = gitRunner
    self.operationQueue = operationQueue
    self.operationCoordinator = operationCoordinator
    self.observeLocal = observeLocal
    self.observeHead = observeHead
    self.refreshApplied = refreshApplied
    self.refreshLocalTruth = refreshLocalTruth
    self.readConsequence = readConsequence
    self.githubService = GitHubService(executor: executor, timeout: timeout)
    self.timeout = timeout
    self.ownerMutation = ownerMutation
  }

  public func authorize(
    _ input: GitHubCreatePolicyInput, liveHead: GitHubCreateHeadObservation
  ) -> GitHubCreatePolicyDecisionWithAuthorization {
    let decision = GitHubCreatePolicy.authorize(input, liveHead: liveHead)
    switch decision {
    case .authorized(let plan):
      return .authorized(
        GitHubCreateAuthorization(
          input: input, liveHead: liveHead, publishPlan: plan))
    case .unavailable(let reason):
      return .unavailable(reason)
    }
  }

  public func submit(
    _ authorization: GitHubCreateAuthorization, title: String, body: Data, draft: Bool,
    metadata: GitHubCreatePullRequestMetadata = .empty,
    operationID: String
  ) async -> GitHubCreateExecutionResult {
    if !GitHubEnvironmentScope.contains(authorization.input.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(authorization.input.localRepositoryID) {
        await self.submit(
          authorization, title: title, body: body, draft: draft, metadata: metadata,
          operationID: operationID)
      }
    }
    if let ownerMutation, authorization.input.localRepositoryID.endpoint == .local {
      return await submitToOwner(
        ownerMutation, authorization: authorization, title: title, body: body,
        draft: draft, metadata: metadata, operationID: operationID)
    }
    guard
      let durableHead = try? GitHubHeadRefIdentity(
        repositoryID: authorization.input.headRepositoryID,
        fullRef: authorization.input.headFullRef,
        objectID: authorization.input.localHeadObjectID),
      let record = try? GitHubDurableUnresolvedMutation(
        operationID: operationID, kind: .create,
        target: .create(
          repositoryID: authorization.input.baseRepositoryID,
          baseRefName: authorization.input.baseRefName, head: durableHead),
        intendedConsequence: .create,
        workingRepositoryID: authorization.input.localRepositoryID)
    else { return GitHubCreateExecutionResult(failure: .staleContext) }
    guard await operationCoordinator.begin(record) == .admitted else {
      return GitHubCreateExecutionResult(failure: .operationExcluded)
    }

    var pushed = false
    do {
      let isCurrent: Bool
      do {
        let duplicate = GitHubEnvironmentScope.current?.remoteBackend?.forwardedGitHub == nil
          ? try await consequenceExists(authorization) : false
        isCurrent = duplicate ? false : try await revalidate(authorization)
      } catch {
        try await operationCoordinator.completeActive(record, outcome: .notApplied)
        return GitHubCreateExecutionResult(failure: .stateUnreadable)
      }
      guard isCurrent else {
        try await operationCoordinator.completeActive(record, outcome: .notApplied)
        return GitHubCreateExecutionResult(failure: .staleContext)
      }
      if authorization.publishPlan.requiresPush {
        let pushSucceeded: Bool
        do { pushSucceeded = try await push(authorization, operationID: operationID) } catch {
          pushSucceeded = false
        }
        guard pushSucceeded else {
          try await operationCoordinator.completeActive(record, outcome: .notApplied)
          return GitHubCreateExecutionResult(failure: .pushFailed)
        }
        pushed = true
        guard try await postPushMatches(authorization) else {
          try await operationCoordinator.completeActive(record, outcome: .notApplied)
          await refreshLocalTruth(authorization)
          return GitHubCreateExecutionResult(
            failure: .staleContext, pushSucceeded: true)
        }
      }

      guard try await consequenceExists(authorization) == false else {
        try await operationCoordinator.completeActive(record, outcome: .notApplied)
        if pushed { await refreshLocalTruth(authorization) }
        return GitHubCreateExecutionResult(
          failure: .unavailable(.existingPullRequest), pushSucceeded: pushed)
      }

      let creation = await githubService.createPullRequest(
        repository: authorization.input.baseRepositoryID,
        base: authorization.input.baseRefName,
        head: createHeadSelector(authorization), title: title, body: body, draft: draft,
        metadata: metadata)
      guard creation.response.didDispatch else {
        try await operationCoordinator.completeActive(record, outcome: .notApplied)
        if pushed { await refreshLocalTruth(authorization) }
        return GitHubCreateExecutionResult(
          failure: .createNotStarted, pushSucceeded: pushed)
      }
      let rejection =
        creation.created && !creation.metadataComplete
        ? "The pull request was created, but some of its details could not be confirmed. Check it on GitHub."
        : (creation.response.succeeded ? nil : "GitHub could not confirm pull request creation.")
      let outcome: GitHubMutationOutcome
      do {
        if creation.created {
          outcome = .applied
        } else {
          outcome = try await consequenceExists(authorization) ? .applied : .notApplied
        }
      } catch {
        outcome = .unresolved
      }
      if outcome == .unresolved {
        do { try await operationCoordinator.markUnresolved(record) } catch {
          if pushed { await refreshLocalTruth(authorization) }
          return GitHubCreateExecutionResult(
            failure: .persistenceFailed, pushSucceeded: pushed,
            terminationBlocked: true)
        }
      } else {
        try await operationCoordinator.completeActive(record, outcome: outcome)
      }
      if outcome == .applied { await refreshApplied(authorization) }
      if pushed && outcome != .applied { await refreshLocalTruth(authorization) }
      return GitHubCreateExecutionResult(
        outcome: outcome,
        failure: outcome == .notApplied && creation.response.refusal != nil
          ? creation.response.refusal.map { .ownerRefused($0) }
          : executionFailure(outcome: outcome, rejection: rejection, metadata: metadata),
        pushSucceeded: pushed,
        formDisposition: outcome == .applied ? .clear : .retain)
    } catch {
      try? await operationCoordinator.completeActive(record, outcome: .notApplied)
      if pushed { await refreshLocalTruth(authorization) }
      return GitHubCreateExecutionResult(failure: .staleContext, pushSucceeded: pushed)
    }
  }

  private func executionFailure(
    outcome: GitHubMutationOutcome, rejection: String?, metadata: GitHubCreatePullRequestMetadata
  ) -> GitHubCreateExecutionFailure? {
    guard let rejection else { return nil }
    if outcome == .applied, metadata != .empty { return .metadataUpdateFailed(rejection) }
    if outcome == .notApplied { return .rejected(rejection) }
    return nil
  }

  private func submitToOwner(
    _ owner: GitHubOwnerMutationWorkflow, authorization: GitHubCreateAuthorization,
    title: String, body: Data, draft: Bool, metadata: GitHubCreatePullRequestMetadata,
    operationID: String
  ) async -> GitHubCreateExecutionResult {
    let input = authorization.input
    guard let localRef = input.localFullRef, let body = String(data: body, encoding: .utf8)
    else { return .init(failure: .staleContext) }
    let plan: ServerGitHubMutation.Create.Publish.Plan = switch authorization.publishPlan {
    case .none: .none
    case .push: .push
    case .publish: .publish
    }
    do {
      let status = try await owner.submit(
        .create(.init(
          baseRef: "refs/heads/\(input.baseRefName)",
          headRepository: input.headRepositoryID.nameWithOwner,
          headRemote: input.upstream?.remoteName ?? input.selectedRemote?.remoteName,
          head: .init(fullRef: input.headFullRef, objectID: input.localHeadObjectID.rawValue),
          localRef: localRef.hasPrefix("refs/heads/") ? localRef : input.headFullRef,
          sourceRef: localRef, title: title, body: body, draft: draft, metadata: metadata,
          publish: .init(plan: plan, expectedRemoteHead: authorization.liveHead.objectID))),
        repository: input.baseRepositoryID, checkout: input.localRepositoryID,
        operationID: operationID, validate: {
          do { return try await self.revalidate(authorization) } catch {
            throw GitHubCreateStateUnreadable()
          }
        })
      let outcome = status.mutationOutcome
      if outcome == .applied {
        await refreshApplied(authorization)
        return .init(
          outcome: outcome,
          failure: status.result?.metadataIncomplete == true
            ? .ownerMetadataIncomplete(status.result?.message) : nil,
          pushSucceeded: status.published, formDisposition: .clear)
      }
      if status.published, !Task.isCancelled { await refreshLocalTruth(authorization) }
      return .init(
        outcome: outcome,
        failure: status.gitHubRefusal.map { .ownerRefused($0) }
          ?? status.serverRefusal.map { .rejected($0) },
        pushSucceeded: status.published)
    } catch is GitHubCreateStateUnreadable {
      return .init(failure: .stateUnreadable)
    } catch ServerGitHubService.Failure.upgradeRequired {
      return .init(failure: .ownerUpgradeRequired)
    } catch GitHubOwnerMutationWorkflow.Failure.staleContext {
      return .init(failure: .staleContext)
    } catch GitHubOwnerMutationWorkflow.Failure.legacyExcluded,
      GitHubOwnerMutationWorkflow.Failure.pendingReceipt
    {
      return .init(failure: .ownerOperationExcluded)
    } catch ServerServiceError.remote(let code, _) where code == "busy" {
      return .init(failure: .ownerOperationExcluded)
    } catch ServerGitHubService.Failure.unconfirmed {
      return .init(outcome: .unresolved)
    } catch {
      return .init(failure: .createNotStarted)
    }
  }

  private func revalidate(_ authorization: GitHubCreateAuthorization) async throws -> Bool {
    let local: GitHubCreatePolicyInput
    do { local = try await observeLocal() } catch GitHubCreateLocalObservationError.remoteIdentityMismatch {
      return false
    }
    let live = try await observeHead(
      authorization.input.headRepositoryID, authorization.input.headFullRef)
    return immutableLocalMatches(local, authorization.input)
      && GitHubCreatePolicy.authorize(local, liveHead: live).publishPlan
        == authorization.publishPlan
  }

  private func postPushMatches(_ authorization: GitHubCreateAuthorization) async throws -> Bool {
    let local = try await observeLocal()
    let live = try await observeHead(
      authorization.input.headRepositoryID, authorization.input.headFullRef)
    let expectedOwner = authorization.input.headRepositoryID.nameWithOwner.split(separator: "/")[0]
    return immutableLocalMatches(local, authorization.input)
      && postPushLocalMatches(local, authorization)
      && GitHubCreatePolicy.supportsHeadOwner(local, liveHead: live)
      && live.ownerLogin.lowercased() == authorization.liveHead.ownerLogin.lowercased()
      && live.ownerLogin.lowercased() == expectedOwner.lowercased()
      && live.repositoryID == authorization.input.headRepositoryID
      && live.fullRef == authorization.input.headFullRef
      && live.objectID == authorization.input.localHeadObjectID
  }

  private func push(
    _ authorization: GitHubCreateAuthorization, operationID: String
  ) async throws -> Bool {
    let remoteName: String
    switch authorization.publishPlan {
    case .none: return true
    case .push(let value, _), .publish(let value, _): remoteName = value
    }
    let input = authorization.input
    guard let localFullRef = input.localFullRef else { return false }
    let request = GitOperationRequest(
      operationID: GitOperationID("github-create-push-\(operationID)"), family: .remote,
      repoRoot: input.localRepositoryID.root, repositoryID: input.localRepositoryID,
      requestID: GitRequestID("github-create-push-\(operationID)"))
    let completion = try await operationQueue.enqueue(request) {
      [gitRunner, githubService, timeout] context in
      let fresh = try await self.observeLocal()
      let live = try await self.observeHead(input.headRepositoryID, input.headFullRef)
      guard try await self.consequenceExists(authorization) == false,
        self.immutableLocalMatches(fresh, input),
        GitHubCreatePolicy.authorize(fresh, liveHead: live).publishPlan
          == authorization.publishPlan,
        try await GitHubCreateRemoteResolver(runner: gitRunner).pushes(
          to: input.headRepositoryID, remote: remoteName,
          localRepositoryID: input.localRepositoryID, service: githubService)
      else {
        throw GitHubCreateQueueError.staleContext
      }
      let result = await gitRunner.run(
        GitCommandRequest(
          repoRoot: context.request.repoRoot, repositoryID: input.localRepositoryID,
          arguments: ["push", remoteName, "\(localFullRef):\(input.headFullRef)"],
          timeout: timeout, requestID: GitRequestID("github-create-push-\(operationID)")))
      guard result.didStart, result.succeeded else { throw GitHubCreateQueueError.pushFailed }
      return GitOperationCompletion(commandStartedDisposition: .succeeded)
    }
    return completion.commandStartedDisposition == .succeeded
  }

  private func consequenceExists(
    _ authorization: GitHubCreateAuthorization
  ) async throws -> Bool {
    let identity = try GitHubCreateConsequenceIdentity(
      baseRepositoryID: authorization.input.baseRepositoryID,
      baseRefName: authorization.input.baseRefName,
      headRepositoryID: authorization.input.headRepositoryID,
      headFullRef: authorization.input.headFullRef,
      headObjectID: authorization.input.localHeadObjectID)
    if let readConsequence { return try await readConsequence(identity) }
    return try await githubService.createConsequence(identity)
  }

  private func immutableLocalMatches(
    _ value: GitHubCreatePolicyInput, _ captured: GitHubCreatePolicyInput
  ) -> Bool {
    value.localRepositoryID == captured.localRepositoryID
      && value.contextGeneration == captured.contextGeneration
      && value.localFullRef == captured.localFullRef
      && value.localHeadObjectID == captured.localHeadObjectID
      && value.baseRepositoryID == captured.baseRepositoryID
      && value.baseRefName == captured.baseRefName
      && value.headRepositoryID == captured.headRepositoryID
      && value.headFullRef == captured.headFullRef
      && !value.existingPullRequest
  }

  private func postPushLocalMatches(
    _ value: GitHubCreatePolicyInput, _ authorization: GitHubCreateAuthorization
  ) -> Bool {
    switch authorization.publishPlan {
    case .none: return true
    case .push(let remoteName, _):
      guard let captured = authorization.input.upstream, let fresh = value.upstream else {
        return false
      }
      return captured.remoteName == remoteName
        && fresh.remoteName == captured.remoteName
        && fresh.repositoryID == captured.repositoryID
        && fresh.remoteTrackingFullRef == captured.remoteTrackingFullRef
        && fresh.objectID == value.localHeadObjectID
        && fresh.ahead == 0 && fresh.behind == 0
    case .publish(let remoteName, _):
      guard authorization.input.upstream == nil,
        let captured = authorization.input.selectedRemote,
        captured.remoteName == remoteName
      else { return false }
      if let fresh = value.upstream {
        return value.selectedRemote == nil
          && fresh.remoteName == captured.remoteName
          && fresh.repositoryID == captured.repositoryID
          && fresh.remoteTrackingFullRef == captured.remoteTrackingFullRef
          && fresh.objectID == value.localHeadObjectID
          && fresh.ahead == 0 && fresh.behind == 0
      }
      guard let fresh = value.selectedRemote else { return false }
      return fresh.remoteName == captured.remoteName
        && fresh.repositoryID == captured.repositoryID
        && fresh.remoteTrackingFullRef == captured.remoteTrackingFullRef
        && fresh.objectID == value.localHeadObjectID
    }
  }

  private func createHeadSelector(_ authorization: GitHubCreateAuthorization) -> String {
    let ref = String(authorization.input.headFullRef.dropFirst("refs/heads/".count))
    if authorization.input.headRepositoryID == authorization.input.baseRepositoryID {
      return ref
    }
    return "\(authorization.liveHead.ownerLogin):\(ref)"
  }

}

public enum GitHubCreatePolicyDecisionWithAuthorization: Equatable, Sendable {
  case authorized(GitHubCreateAuthorization)
  case unavailable(GitHubCreateUnavailableReason)

  public var authorization: GitHubCreateAuthorization? {
    guard case .authorized(let value) = self else { return nil }
    return value
  }
}

private enum GitHubCreateQueueError: Error {
  case staleContext
  case pushFailed
}
