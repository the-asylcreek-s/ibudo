import Foundation
import IbudoCore

public struct GitHubCheckoutLiveContext: Equatable, Sendable {
  public let presentation: GitHubPullRequestPresentationIdentity
  public let localRepositoryID: GitRepositoryID
  public let localFullRef: String?
  public let localHeadObjectID: GitObjectID
  public let workingTreeDirty: Bool

  public init(
    presentation: GitHubPullRequestPresentationIdentity,
    localRepositoryID: GitRepositoryID, localFullRef: String?,
    localHeadObjectID: GitObjectID, workingTreeDirty: Bool
  ) {
    self.presentation = presentation
    self.localRepositoryID = localRepositoryID
    self.localFullRef = localFullRef
    self.localHeadObjectID = localHeadObjectID
    self.workingTreeDirty = workingTreeDirty
  }

  public func confirmationBinding() throws -> GitHubCheckoutConfirmationBinding {
    try GitHubCheckoutConfirmationBinding(
      presentation: presentation, localRepositoryID: localRepositoryID,
      localFullRef: localFullRef, localHeadObjectID: localHeadObjectID,
      workingTreeDirty: workingTreeDirty)
  }
}

public struct GitHubCheckoutAuthorization: Equatable, Sendable {
  public let context: GitHubCheckoutLiveContext
  public let confirmationID: GitHubConfirmationID?

  public init(context: GitHubCheckoutLiveContext, confirmationID: GitHubConfirmationID?) {
    self.context = context
    self.confirmationID = confirmationID
  }
}

public enum GitHubCheckoutResult: Equatable, Sendable {
  case succeeded
  case commandFailed
  case commandNotStarted
  case stalePresentation
  case confirmationInvalid(GitHubConfirmationDecision)
  case operationExcluded
}

public actor GitHubCheckoutPullRequestService {
  public typealias Observe = @Sendable () async throws -> GitHubCheckoutLiveContext
  public typealias RefreshLocal = @Sendable (Set<GitOperationRefreshDomain>) async -> Void
  public typealias RefreshCurrentPullRequest = @Sendable () async -> Void

  private let runner: GitHubCommandRunning
  private let queue: GitOperationQueue
  private let coordinator: GitHubOperationCoordinator
  private let confirmations: GitHubMutationConfirmationAuthority
  private let observe: Observe
  private let refreshLocal: RefreshLocal
  private let refreshCurrentPullRequest: RefreshCurrentPullRequest
  private let timeout: TimeInterval

  public init(
    runner: GitHubCommandRunning, queue: GitOperationQueue,
    coordinator: GitHubOperationCoordinator,
    confirmations: GitHubMutationConfirmationAuthority = GitHubMutationConfirmationAuthority(),
    observe: @escaping Observe, refreshLocal: @escaping RefreshLocal,
    refreshCurrentPullRequest: @escaping RefreshCurrentPullRequest,
    timeout: TimeInterval = 30
  ) {
    self.runner = runner
    self.queue = queue
    self.coordinator = coordinator
    self.confirmations = confirmations
    self.observe = observe
    self.refreshLocal = refreshLocal
    self.refreshCurrentPullRequest = refreshCurrentPullRequest
    self.timeout = timeout
  }

  public func prepare(_ context: GitHubCheckoutLiveContext) async throws
    -> GitHubCheckoutAuthorization
  {
    let confirmationID: GitHubConfirmationID?
    if context.workingTreeDirty {
      confirmationID = await confirmations.issue(.checkout(try context.confirmationBinding()))
    } else {
      confirmationID = nil
    }
    return GitHubCheckoutAuthorization(context: context, confirmationID: confirmationID)
  }

  public func checkout(
    _ authorization: GitHubCheckoutAuthorization, operationID: String
  ) async -> GitHubCheckoutResult {
    if !GitHubEnvironmentScope.contains(authorization.context.localRepositoryID.root) {
      return await GitHubEnvironmentScope.withRoot(authorization.context.localRepositoryID.root) {
        await self.checkout(authorization, operationID: operationID)
      }
    }
    if authorization.context.workingTreeDirty {
      guard let id = authorization.confirmationID else {
        return .confirmationInvalid(.missing)
      }
      guard let binding = try? authorization.context.confirmationBinding() else {
        return .confirmationInvalid(.mismatched)
      }
      let decision = await confirmations.consume(
        id, matching: .checkout(binding))
      guard decision == .authorized else { return .confirmationInvalid(decision) }
    } else if authorization.confirmationID != nil {
      return .confirmationInvalid(.mismatched)
    }

    let captured = authorization.context
    let request = GitOperationRequest(
      operationID: GitOperationID(operationID), family: .branch,
      repoRoot: captured.localRepositoryID.root,
      requestID: GitRequestID(operationID), retrySuitability: .notRetryable)
    do {
      let completion = try await queue.enqueue(request) { [self] operation in
        guard
          await coordinator.ownership(
            for: captured.presentation.pullRequestID.repositoryID) == nil
        else { throw Self.checkoutExcludedError(repoRoot: operation.request.repoRoot) }
        guard let live = try? await observe(), live == captured else {
          throw CheckoutRefusal.stale
        }
        guard
          await coordinator.ownership(
            for: captured.presentation.pullRequestID.repositoryID) == nil
        else { throw Self.checkoutExcludedError(repoRoot: operation.request.repoRoot) }
        let command = GitHubService(commandRunner: runner, timeout: timeout).checkoutRequest(
          repository: captured.presentation.pullRequestID.repositoryID,
          number: captured.presentation.pullRequestID.number,
          currentDirectory: operation.request.repoRoot)
        let result = await runner.run(command)
        guard result.didStart, result.startFailure == nil else {
          throw CheckoutRefusal.notStarted
        }
        let disposition: GitCommandStartedDisposition =
          result.succeeded
          ? .succeeded
          : .failed(Self.checkoutCommandError(repoRoot: operation.request.repoRoot))
        return GitOperationCompletion(
          refreshDomains: [.branch, .status, .history],
          commandStartedDisposition: disposition)
      }
      guard let disposition = completion.commandStartedDisposition else {
        return .commandNotStarted
      }
      await refreshLocal(completion.refreshDomains)
      switch disposition {
      case .succeeded:
        await refreshCurrentPullRequest()
        return .succeeded
      case .failed:
        return .commandFailed
      }
    } catch let error as GitContractError
      where error.diagnosticCode == "github_checkout_operation_excluded"
    {
      return .operationExcluded
    } catch CheckoutRefusal.stale {
      return .stalePresentation
    } catch CheckoutRefusal.notStarted {
      return .commandNotStarted
    } catch {
      return .stalePresentation
    }
  }

  private enum CheckoutRefusal: Error { case stale, notStarted }

  private static func checkoutCommandError(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .commandFailed, repoRoot: repoRoot, operationFamily: .branch,
      diagnosticCode: "github_checkout_failed", retrySuitability: .notRetryable,
      message: "Pull request checkout failed.")
  }

  private static func checkoutExcludedError(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .operationBusy, repoRoot: repoRoot, operationFamily: .branch,
      diagnosticCode: "github_checkout_operation_excluded",
      retrySuitability: .notRetryable,
      message: "Pull request checkout is blocked by an active GitHub mutation.")
  }
}
