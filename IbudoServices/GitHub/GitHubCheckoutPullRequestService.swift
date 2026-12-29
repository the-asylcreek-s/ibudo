import Foundation
import IbudoCore
import os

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
  /// Git's own words, empty when it said nothing.
  case commandFailed(reason: String)
  case commandNotStarted
  case stalePresentation
  case confirmationInvalid(GitHubConfirmationDecision)
  case operationExcluded
  case otherWorktree(message: String)
  case cancelled
  case outcomeUncertain
}

public actor GitHubCheckoutPullRequestService {
  public typealias Observe = @Sendable () async throws -> GitHubCheckoutLiveContext
  public typealias RefreshLocal = @Sendable (Set<GitOperationRefreshDomain>) async -> Void
  public typealias RefreshCurrentPullRequest = @Sendable () async -> Void

  private let runner: GitCommandRunning
  private let queue: GitOperationQueue
  private let coordinator: GitHubOperationCoordinator
  private let confirmations: GitHubMutationConfirmationAuthority
  private let observe: Observe
  private let refreshLocal: RefreshLocal
  private let refreshCurrentPullRequest: RefreshCurrentPullRequest
  private let credentialResolver: any GitHubCredentialResolving
  private let environmentResolver: any RepositoryEnvironmentResolving
  private let timeout: TimeInterval

  public init(
    runner: GitCommandRunning, queue: GitOperationQueue,
    coordinator: GitHubOperationCoordinator,
    confirmations: GitHubMutationConfirmationAuthority = GitHubMutationConfirmationAuthority(),
    observe: @escaping Observe, refreshLocal: @escaping RefreshLocal,
    refreshCurrentPullRequest: @escaping RefreshCurrentPullRequest,
    environmentResolver: any RepositoryEnvironmentResolving = RepositoryEnvironmentResolver(),
    credentialResolver: any GitHubCredentialResolving = GitHubCredentialResolver(),
    timeout: TimeInterval = 30
  ) {
    self.runner = runner
    self.queue = queue
    self.coordinator = coordinator
    self.confirmations = confirmations
    self.observe = observe
    self.refreshLocal = refreshLocal
    self.refreshCurrentPullRequest = refreshCurrentPullRequest
    self.credentialResolver = credentialResolver
    self.environmentResolver = environmentResolver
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
    _ authorization: GitHubCheckoutAuthorization, operationID: String,
    backend: GitHubRemoteBackend? = nil
  ) async -> GitHubCheckoutResult {
    guard !Task.isCancelled else { return .cancelled }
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
      repoRoot: captured.localRepositoryID.root, repositoryID: captured.localRepositoryID,
      requestID: GitRequestID(operationID), retrySuitability: .notRetryable)
    // `GitContractError` keeps 240 characters, which cuts Git's list of blocked files short.
    let gitReason = OSAllocatedUnfairLock(initialState: "")
    do {
      // End the mutation's lease before panel refreshes acquire their own scopes.
      let completion = try await GitHubEnvironmentScope.withRepository(
        captured.localRepositoryID, backend: backend
      ) {
        try await queue.enqueue(request) { [self] operation in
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
          let result = try await GitHubNativePullRequestCheckout(
            runner: runner, environmentResolver: environmentResolver,
            credentialResolver: credentialResolver, timeout: timeout
          ).checkout(captured)
          if result.outcomeUncertain || result.cancelled {
            throw GitContractError(
              code: .commandFailed, repoRoot: operation.request.repoRoot, operationFamily: .branch,
              diagnosticCode: result.outcomeUncertain
                ? "github_checkout_uncertain" : "github_checkout_cancelled",
              retrySuitability: .notRetryable, message: "Pull request checkout was interrupted.")
          }
          guard result.didStart else { throw CheckoutRefusal.notStarted }
          let stderr = result.stderrPreview.trimmingCharacters(in: .whitespacesAndNewlines)
          gitReason.withLock { $0 = stderr }
          let disposition: GitCommandStartedDisposition =
            result.succeeded
            ? .succeeded
            : .failed(
              Self.checkoutCommandError(
                repoRoot: operation.request.repoRoot, stderr: stderr))
          return GitOperationCompletion(
            refreshDomains: [.branch, .status, .history],
            commandStartedDisposition: disposition)
        }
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
        return .commandFailed(reason: gitReason.withLock { $0 })
      }
    } catch let error as GitContractError
      where error.diagnosticCode == "github_checkout_operation_excluded"
    {
      return .operationExcluded
    } catch let error as GitContractError
      where error.diagnosticCode == "github_checkout_other_worktree"
    {
      return .otherWorktree(message: error.message)
    } catch let error as GitContractError where error.diagnosticCode == "git_connection_dropped" {
      return .commandNotStarted
    } catch CheckoutRefusal.stale {
      return Task.isCancelled ? .cancelled : .stalePresentation
    } catch CheckoutRefusal.notStarted {
      return .commandNotStarted
    } catch let error as GitContractError where error.diagnosticCode == "github_checkout_uncertain"
    {
      return .outcomeUncertain
    } catch let error as GitContractError where error.diagnosticCode == "github_checkout_cancelled"
    {
      return .cancelled
    } catch {
      return Task.isCancelled ? .cancelled : .stalePresentation
    }
  }

  private enum CheckoutRefusal: Error { case stale, notStarted }

  private static func checkoutCommandError(repoRoot: String, stderr: String) -> GitContractError {
    GitContractError(
      code: .commandFailed, repoRoot: repoRoot, operationFamily: .branch,
      diagnosticCode: "github_checkout_failed", retrySuitability: .notRetryable,
      message: GitDiagnosticText.domainMessage(stderr))
  }

  private static func checkoutExcludedError(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .operationBusy, repoRoot: repoRoot, operationFamily: .branch,
      diagnosticCode: "github_checkout_operation_excluded",
      retrySuitability: .notRetryable,
      message: "Pull request checkout is blocked by an active GitHub mutation.")
  }
}
