import Foundation
import IbudoCore

public struct GitHubOwnerMutationWorkflow: Sendable {
  public enum Failure: Error, Equatable, Sendable {
    case legacyExcluded
  }

  public typealias Client = @Sendable (GitRepositoryID) async throws -> ServerGitHubService
  private let client: Client
  private let coordinator: GitHubOperationCoordinator
  private let reconcile: @Sendable (GitHubDurableUnresolvedMutation) async -> Void

  public init(
    client: @escaping Client, coordinator: GitHubOperationCoordinator,
    reconcile: @escaping @Sendable (GitHubDurableUnresolvedMutation) async -> Void
  ) {
    self.client = client
    self.coordinator = coordinator
    self.reconcile = reconcile
  }

  func drainLegacy(_ repository: GitHubRepositoryID) async throws {
    try await coordinator.restoreUnresolved()
    if case .reconcile(let record) = await coordinator.syncDisposition(for: repository) {
      await reconcile(record)
    }
    guard await coordinator.syncDisposition(for: repository) == .ordinary else {
      throw Failure.legacyExcluded
    }
  }

  func submit(
    _ intent: ServerGitHubMutation, repository: GitHubRepositoryID,
    checkout: GitRepositoryID, operationID: String
  ) async throws -> ServerGitHubMutationStatus {
    let owner = try await client(checkout)
    try owner.requireJournal()
    try await drainLegacy(repository)
    let status = try await owner.begin(intent, repository: repository, operationID: operationID)
    return await wait(status) { try await owner.complete(operationID) }
  }

  public func listUnfinished(checkout: GitRepositoryID) async throws
    -> [ServerGitHubMutationStatus]
  {
    try await client(checkout).listUnfinished()
  }

  public func recover(
    _ operationID: String, checkout: GitRepositoryID
  ) async throws -> ServerGitHubMutationStatus {
    let owner = try await client(checkout)
    let status = try await owner.recover(operationID)
    // Recovery can use another checkout in the repository. Complete is scoped
    // to the original checkout, so follow recovery through the repository list.
    return await wait(status) {
      let unfinished = try await owner.listUnfinished()
      if let current = unfinished.first(where: { $0.operationID == operationID }) {
        return current
      }
      // A receipt from another checkout is available through recover.
      return try await owner.recover(operationID)
    }
  }

  private func wait(
    _ initial: ServerGitHubMutationStatus,
    read: () async throws -> ServerGitHubMutationStatus
  ) async -> ServerGitHubMutationStatus {
    var status = initial
    while status.running && status.result == nil {
      do {
        try await Task.sleep(for: .milliseconds(250))
        status = try await read()
      } catch {
        return status
      }
    }
    return status
  }
}

extension ServerGitHubMutationStatus {
  var mutationOutcome: GitHubMutationOutcome {
    switch result?.outcome {
    case .applied, .queued: .applied
    case .notApplied: .notApplied
    case nil: .unresolved
    }
  }

  func cleanupReport(
    for requested: GitHubMergeCleanupProgress
  ) -> GitHubMergeCleanupReport {
    let completed = requested.requested.filter { step in
      switch step {
      case .switchBranch: cleanupCompleted & 1 != 0
      case .deleteLocalHead: cleanupCompleted & 2 != 0
      case .deleteRemoteHead: cleanupCompleted & 4 != 0
      }
    }
    let progress =
      (try? GitHubMergeCleanupProgress(
        requested: requested.requested, completed: completed)) ?? requested
    let steps = requested.requested.map { step in
      let issue = result?.cleanupIssues?.first { $0.step == step }
      return GitHubMergeCleanupStepResult(
        step: step, status: completed.contains(step) ? .completed : (issue?.status ?? .failed),
        message: issue?.message, diagnosticCode: issue?.code)
    }
    return GitHubMergeCleanupReport(progress: progress, steps: steps)
  }
}

extension ServerGitHubMutation.PullRequest {
  init?(_ presentation: GitHubPullRequestPresentationIdentity) {
    guard let headRepository = presentation.headRepositoryID else { return nil }
    self.init(
      baseRef: "refs/heads/\(presentation.baseRefName)",
      headRepository: headRepository.nameWithOwner,
      head: .init(
        fullRef: "refs/heads/\(presentation.headRefName)",
        objectID: presentation.headObjectID.rawValue))
  }
}

extension ServerGitHubMutation.Ref {
  init(_ identity: GitHubLocalRefIdentity) {
    self.init(fullRef: identity.fullRef, objectID: identity.objectID.rawValue)
  }
}
