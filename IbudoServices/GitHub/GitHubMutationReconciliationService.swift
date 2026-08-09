import IbudoCore

public actor GitHubMutationReconciliationService {
  public typealias CreateConsequence =
    @Sendable (GitHubCreateConsequenceIdentity) async throws -> Bool
  public typealias ReconcilePullRequest =
    @Sendable (GitHubDurableUnresolvedMutation) async -> GitHubMutationOutcome

  private let coordinator: GitHubOperationCoordinator
  private let createConsequence: CreateConsequence
  private let reconcilePullRequest: ReconcilePullRequest

  public init(
    coordinator: GitHubOperationCoordinator,
    createConsequence: @escaping CreateConsequence,
    reconcilePullRequest: @escaping ReconcilePullRequest
  ) {
    self.coordinator = coordinator
    self.createConsequence = createConsequence
    self.reconcilePullRequest = reconcilePullRequest
  }

  public func reconcile(_ record: GitHubDurableUnresolvedMutation) async
    -> GitHubMutationOutcome?
  {
    switch (record.kind, record.target, record.intendedConsequence) {
    case (.create, .create(let repositoryID, let baseRefName, let head), .create):
      return await reconcileCreate(
        record, repositoryID: repositoryID, baseRefName: baseRefName, head: head)
    case (.close, .pullRequest, .close), (.merge, .merge, .merge):
      let outcome = await reconcilePullRequest(record)
      guard outcome == .applied || outcome == .notApplied,
        await coordinator.syncDisposition(for: record.repositoryID) == .ordinary
      else { return nil }
      return outcome
    default:
      return nil
    }
  }

  private func reconcileCreate(
    _ record: GitHubDurableUnresolvedMutation, repositoryID: GitHubRepositoryID,
    baseRefName: String, head: GitHubHeadRefIdentity
  ) async -> GitHubMutationOutcome? {
    guard let headObjectID = head.objectID,
      await coordinator.beginReconciliation(record)
    else { return nil }
    let outcome: GitHubMutationOutcome
    do {
      let identity = try GitHubCreateConsequenceIdentity(
        baseRepositoryID: repositoryID, baseRefName: baseRefName,
        headRepositoryID: head.repositoryID, headFullRef: head.fullRef,
        headObjectID: headObjectID)
      outcome = try await createConsequence(identity) ? .applied : .notApplied
    } catch {
      outcome = .unresolved
    }
    do {
      try await coordinator.completeReconciliation(record, outcome: outcome)
    } catch {
      return nil
    }
    return outcome == .applied || outcome == .notApplied ? outcome : nil
  }
}
