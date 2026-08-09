import IbudoCore
import IbudoServices
import Testing

@Suite("GitHub production reconciliation routing")
struct GitHubProductionReconciliationSwiftPMTests {
  @Test
  func createUsesExactPersistedConsequenceAndCompletesThroughCoordinator() async throws {
    let fixture = try GitHubMutationFixture()
    let head = try GitHubHeadRefIdentity(
      repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
      objectID: fixture.headOID)
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "create", kind: .create,
      target: .create(
        repositoryID: fixture.repository, baseRefName: "main", head: head),
      intendedConsequence: .create)
    let persistence = ProductionReconciliationPersistence(record)
    let coordinator = persistence.coordinator()
    try await coordinator.restoreUnresolved()
    let evidence = ProductionReconciliationEvidence()
    let service = GitHubMutationReconciliationService(
      coordinator: coordinator,
      createConsequence: { identity in
        await evidence.recordCreate(identity)
        return true
      },
      reconcilePullRequest: { record in
        await evidence.recordPullRequest(record)
        return .unresolved
      })

    #expect(await service.reconcile(record) == .applied)
    #expect(
      await evidence.creates == [
        try GitHubCreateConsequenceIdentity(
          baseRepositoryID: fixture.repository, baseRefName: "main",
          headRepositoryID: fixture.headRepository, headFullRef: "refs/heads/feature",
          headObjectID: fixture.headOID)
      ])
    #expect(await evidence.pullRequests.isEmpty)
    #expect(await persistence.deleted == [fixture.repository])
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .ordinary)
  }

  @Test(arguments: [GitHubOperationKind.close, .merge])
  func closeAndMergeDelegateExactRecordToPullRequestReconciler(
    _ kind: GitHubOperationKind
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let record: GitHubDurableUnresolvedMutation
    if kind == .close {
      record = try fixture.closeRecord(operationID: "close")
    } else {
      record = try GitHubDurableUnresolvedMutation(
        operationID: "merge", kind: .merge,
        target: .merge(
          GitHubPullRequestID(repositoryID: fixture.repository, number: 7),
          head: GitHubHeadRefIdentity(
            repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
            objectID: fixture.headOID)),
        intendedConsequence: .merge(.immediate))
    }
    let persistence = ProductionReconciliationPersistence(record)
    let coordinator = persistence.coordinator()
    try await coordinator.restoreUnresolved()
    let evidence = ProductionReconciliationEvidence()
    let service = GitHubMutationReconciliationService(
      coordinator: coordinator,
      createConsequence: { identity in
        await evidence.recordCreate(identity)
        return false
      },
      reconcilePullRequest: { exact in
        await evidence.recordPullRequest(exact)
        guard await coordinator.beginReconciliation(exact) else { return .unresolved }
        try? await coordinator.completeReconciliation(exact, outcome: .applied)
        return .applied
      })

    #expect(await service.reconcile(record) == .applied)
    #expect(await evidence.creates.isEmpty)
    #expect(await evidence.pullRequests == [record])
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .ordinary)
  }
}

private actor ProductionReconciliationPersistence {
  let record: GitHubDurableUnresolvedMutation
  private(set) var deleted: [GitHubRepositoryID] = []

  init(_ record: GitHubDurableUnresolvedMutation) {
    self.record = record
  }

  nonisolated func coordinator() -> GitHubOperationCoordinator {
    let record = self.record
    return GitHubOperationCoordinator(
      loadUnresolved: { [record] }, saveUnresolved: { _ in },
      deleteUnresolved: { await self.delete($0) })
  }

  private func delete(_ repositoryID: GitHubRepositoryID) {
    deleted.append(repositoryID)
  }
}

private actor ProductionReconciliationEvidence {
  private(set) var creates: [GitHubCreateConsequenceIdentity] = []
  private(set) var pullRequests: [GitHubDurableUnresolvedMutation] = []

  func recordCreate(_ identity: GitHubCreateConsequenceIdentity) {
    creates.append(identity)
  }

  func recordPullRequest(_ record: GitHubDurableUnresolvedMutation) {
    pullRequests.append(record)
  }
}
