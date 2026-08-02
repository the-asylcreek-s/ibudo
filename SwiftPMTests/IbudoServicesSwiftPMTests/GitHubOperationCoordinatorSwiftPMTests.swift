import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubOperationCoordinatorSwiftPMTests")
struct GitHubOperationCoordinatorSwiftPMTests {
  @Test
  func startupIsFailClosedAndRestoreRequiresNoReader() async throws {
    let repository = try repository("base/repo")
    let record = try unresolved(repository: repository, operationID: "restored")
    let recorder = DurableRecorder(records: [record])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await recorder.load() },
      saveUnresolved: { await recorder.save($0) },
      deleteUnresolved: { await recorder.delete($0) })

    #expect(
      await coordinator.begin(try unresolved(repository: repository, operationID: "new"))
        == .startupNotRestored)
    try await coordinator.restoreUnresolved()

    #expect(await recorder.loadCount == 1)
    #expect(await coordinator.syncDisposition(for: repository) == .reconcile(record))
  }

  @Test
  func exactRepositoryExclusionAllowsDifferentRepositoriesConcurrently() async throws {
    let coordinator = coordinator()
    try await coordinator.restoreUnresolved()
    let first = try repository("base/one")
    let second = try repository("base/two")

    let firstRecord = try unresolved(repository: first, operationID: "one")
    let conflictingRecord = try unresolved(repository: first, operationID: "other")
    let secondRecord = try unresolved(repository: second, operationID: "two")
    #expect(await coordinator.begin(firstRecord) == .admitted)
    #expect(await coordinator.syncDisposition(for: first) == .refusedActiveMutation)
    #expect(await coordinator.begin(conflictingRecord) == .excluded)
    #expect(await coordinator.begin(secondRecord) == .admitted)
  }

  @Test
  func completionRequiresTheExactActiveBinding() async throws {
    let repository = try repository("base/repo")
    let coordinator = coordinator()
    try await coordinator.restoreUnresolved()
    let active = try unresolved(repository: repository, operationID: "active")
    let mismatched = try GitHubDurableUnresolvedMutation(
      operationID: "active", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 8)),
      intendedConsequence: .close)
    #expect(await coordinator.begin(active) == .admitted)

    await #expect(throws: GitHubOperationCoordinatorError.ownershipMismatch) {
      try await coordinator.completeActive(mismatched, outcome: .applied)
    }
    #expect(await coordinator.ownership(for: repository)?.state == .active)
    try await coordinator.completeActive(active, outcome: .applied)
    #expect(await coordinator.ownership(for: repository) == nil)
  }

  @Test
  func unresolvedIsSavedBeforeActiveResourcesReleaseAndSurvivesViewDetachment() async throws {
    let repository = try repository("base/repo")
    let recorder = DurableRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await recorder.load() }, saveUnresolved: { await recorder.save($0) },
      deleteUnresolved: { await recorder.delete($0) })
    try await coordinator.restoreUnresolved()
    let record = try unresolved(repository: repository, operationID: "active")
    #expect(await coordinator.begin(record) == .admitted)

    try await coordinator.markUnresolved(record)
    await coordinator.detachView(repositoryID: repository)

    #expect(await recorder.events == ["save:active"])
    #expect(await coordinator.ownership(for: repository)?.state == .unresolved)
    #expect(await coordinator.syncDisposition(for: repository) == .reconcile(record))
  }

  @Test
  func unresolvedRetentionAndAuthoritativeDeletionReopenAdmission() async throws {
    let repository = try repository("base/repo")
    let record = try unresolved(repository: repository, operationID: "pending")
    let recorder = DurableRecorder(records: [record])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await recorder.load() }, saveUnresolved: { await recorder.save($0) },
      deleteUnresolved: { await recorder.delete($0) })
    try await coordinator.restoreUnresolved()

    try await coordinator.recordReconciliation(.unresolved, for: record)
    let retry = try unresolved(repository: repository, operationID: "retry")
    #expect(await coordinator.begin(retry) == .excluded)
    #expect(await recorder.events.isEmpty)

    try await coordinator.recordReconciliation(.applied, for: record)
    #expect(await recorder.events == ["delete:base/repo"])
    #expect(await coordinator.begin(retry) == .admitted)
  }

  @Test
  func concurrentRestoreSharesOneInFlightLoadAndRemainsFailClosed() async throws {
    let repository = try repository("base/repo")
    let record = try unresolved(repository: repository, operationID: "restored")
    let gate = SuspendedDurableLoad(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { try await gate.load() }, saveUnresolved: { _ in },
      deleteUnresolved: { _ in })

    let first = Task { try await coordinator.restoreUnresolved() }
    await gate.waitUntilSuspended()
    let second = Task { try await coordinator.restoreUnresolved() }
    await Task.yield()
    #expect(
      await coordinator.begin(try unresolved(repository: repository, operationID: "new"))
        == .startupNotRestored)
    #expect(await gate.loadCount == 1)

    await gate.resume()
    try await first.value
    try await second.value
    #expect(await gate.loadCount == 1)
    #expect(await coordinator.syncDisposition(for: repository) == .reconcile(record))
  }

  @Test
  func failedSaveRetainsPersistenceExclusionUntilExactRetrySucceeds() async throws {
    let repository = try repository("base/repo")
    let original = try unresolved(repository: repository, operationID: "active")
    let different = try GitHubDurableUnresolvedMutation(
      operationID: "active", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 8)),
      intendedConsequence: .close)
    let gate = SuspendedDurableSave()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { try await gate.save($0) },
      deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    #expect(await coordinator.begin(original) == .admitted)

    let persistence = Task { try await coordinator.markUnresolved(original) }
    await gate.waitUntilSuspended()
    #expect(await coordinator.ownership(for: repository)?.state == .persistingUnresolved)
    #expect(await coordinator.syncDisposition(for: repository) == .refusedActiveMutation)
    await #expect(throws: GitHubOperationCoordinatorError.self) {
      try await coordinator.markUnresolved(different)
    }
    await gate.fail()
    await #expect(throws: DurableTestError.self) { try await persistence.value }

    #expect(await coordinator.ownership(for: repository)?.state == .persistingUnresolved)
    #expect(await coordinator.syncDisposition(for: repository) == .refusedActiveMutation)
    #expect(await coordinator.begin(different) == .excluded)

    await gate.succeedNext()
    try await coordinator.retryPendingPersistence(original)

    #expect(await coordinator.ownership(for: repository)?.state == .unresolved)
    #expect(await coordinator.syncDisposition(for: repository) == .reconcile(original))
  }

  @Test
  func failedCleanupProgressSaveRetriesTheAdvancedRecord() async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBindingWithCleanup()
    let original = try GitHubDurableUnresolvedMutation(
      operationID: "cleanup-persistence", kind: .merge,
      target: .merge(
        binding.presentation.pullRequestID,
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: binding.cleanup,
      cleanupBindings: binding.cleanupBindings)
    let advancedProgress = try GitHubMergeCleanupProgress(
      requested: binding.cleanup.requested, completed: [.deleteRemoteHead])
    let advanced = try original.updatingCleanup(advancedProgress)
    let gate = SuspendedDurableSave()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { try await gate.save($0) },
      deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    #expect(await coordinator.begin(original) == .admitted)

    let persistence = Task { try await coordinator.updateActive(original, as: advanced) }
    await gate.waitUntilSuspended()
    await gate.fail()
    await #expect(throws: DurableTestError.self) { try await persistence.value }
    #expect(await coordinator.ownership(for: fixture.repository)?.state == .persistingUnresolved)

    await gate.succeedNext()
    let retried = try await coordinator.terminateStartedMutation(
      operationID: original.operationID)

    #expect(retried == advanced)
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .reconcile(advanced))
  }

  @Test
  func activeReconciliationPersistsAndOwnsEveryAdvancedCleanupCheckpoint() async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBindingWithCleanup()
    let requested: [GitHubCleanupStep] = [
      .switchBranch, .deleteLocalHead, .deleteRemoteHead,
    ]
    let cleanup = try GitHubMergeCleanupProgress(requested: requested, completed: [])
    let cleanupBindings = try GitHubMergeCleanupBindings(
      progress: cleanup, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: fixture.localOID),
      switchTarget: GitHubLocalRefIdentity(
        fullRef: "refs/heads/main",
        objectID: GitObjectID(String(repeating: "b", count: 40))),
      remoteHead: GitHubHeadRefIdentity(
        repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
        objectID: fixture.headOID))
    let original = try GitHubDurableUnresolvedMutation(
      operationID: "restored-cleanup-checkpoint", kind: .merge,
      target: .merge(
        binding.presentation.pullRequestID,
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: cleanup,
      cleanupBindings: cleanupBindings)
    let persistence = DurableRecorder(records: [original])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() },
      saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    #expect(await coordinator.beginReconciliation(original))
    let firstProgress = try GitHubMergeCleanupProgress(
      requested: requested, completed: [.switchBranch])
    let first = try original.updatingCleanup(firstProgress)
    let secondProgress = try GitHubMergeCleanupProgress(
      requested: requested, completed: [.switchBranch, .deleteLocalHead])
    let second = try first.updatingCleanup(secondProgress)

    try await coordinator.updateActive(original, as: first)
    try await coordinator.updateActive(first, as: second)

    #expect(await persistence.records == [second])
    #expect(await persistence.events == [
      "save:restored-cleanup-checkpoint", "save:restored-cleanup-checkpoint",
    ])
  }

  @Test
  func terminationPersistsBeforeReleasingProcessAndNotAppliedReopens() async throws {
    let repository = try repository("base/repo")
    let record = try unresolved(repository: repository, operationID: "termination")
    let recorder = DurableRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { await recorder.save($0) },
      deleteUnresolved: { await recorder.delete($0) })
    try await coordinator.restoreUnresolved()
    #expect(await coordinator.begin(record) == .admitted)

    try await coordinator.terminateStartedMutation(record)

    #expect(await recorder.events == ["save:termination"])
    #expect(await coordinator.ownership(for: repository)?.processResourcesHeld == false)
    try await coordinator.recordReconciliation(.notApplied, for: record)
    #expect(await recorder.events == ["save:termination", "delete:base/repo"])
    #expect(await coordinator.begin(record) == .admitted)
  }

  @Test
  func reconciliationDeleteHasExactExclusiveOwnershipAcrossSuspension() async throws {
    let repository = try repository("base/repo")
    let old = try unresolved(repository: repository, operationID: "old")
    let replacement = try unresolved(repository: repository, operationID: "replacement")
    let gate = SuspendedDurableDelete()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [old] }, saveUnresolved: { _ in },
      deleteUnresolved: { try await gate.delete($0) })
    try await coordinator.restoreUnresolved()

    let deletion = Task { try await coordinator.recordReconciliation(.applied, for: old) }
    await gate.waitUntilSuspended()
    #expect(await coordinator.syncDisposition(for: repository) == .refusedActiveMutation)
    #expect(await coordinator.begin(replacement) == .excluded)
    await #expect(throws: GitHubOperationCoordinatorError.ownershipMismatch) {
      try await coordinator.recordReconciliation(.applied, for: old)
    }
    #expect(await gate.deleteCount == 1)

    await gate.resume()
    try await deletion.value
    #expect(await coordinator.begin(replacement) == .admitted)
    try await coordinator.markUnresolved(replacement)
    await #expect(throws: GitHubOperationCoordinatorError.ownershipMismatch) {
      try await coordinator.recordReconciliation(.notApplied, for: old)
    }
    #expect(await coordinator.syncDisposition(for: repository) == .reconcile(replacement))
  }

  @Test
  func failedReconciliationDeleteRestoresTheExactUnresolvedRecord() async throws {
    let repository = try repository("base/repo")
    let record = try unresolved(repository: repository, operationID: "old")
    let gate = SuspendedDurableDelete()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [record] }, saveUnresolved: { _ in },
      deleteUnresolved: { try await gate.delete($0) })
    try await coordinator.restoreUnresolved()

    let deletion = Task { try await coordinator.recordReconciliation(.applied, for: record) }
    await gate.waitUntilSuspended()
    await gate.fail()
    await #expect(throws: DurableTestError.failed) { try await deletion.value }

    #expect(await coordinator.syncDisposition(for: repository) == .reconcile(record))
    #expect(await coordinator.ownership(for: repository)?.state == .unresolved)
  }

  @Test
  func ownershipObserverPublishesActiveUnresolvedAndReleasedTransitions() async throws {
    let repository = try repository("base/repo")
    let record = try unresolved(repository: repository, operationID: "observed")
    let recorder = OwnershipTransitionRecorder()
    let coordinator = coordinator()
    await coordinator.setOwnershipObserver { repositoryID in
      await recorder.record(repositoryID)
    }
    try await coordinator.restoreUnresolved()

    #expect(await coordinator.begin(record) == .admitted)
    try await coordinator.markUnresolved(record)
    guard await coordinator.beginReconciliation(record) else {
      Issue.record("Expected unresolved reconciliation admission")
      return
    }
    try await coordinator.completeReconciliation(record, outcome: .applied)

    #expect(
      await recorder.repositories == [repository, repository, repository, repository, repository])
  }

  private func coordinator() -> GitHubOperationCoordinator {
    GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  private func repository(_ name: String) throws -> GitHubRepositoryID {
    try GitHubRepositoryID(host: "github.com", nameWithOwner: name)
  }

  private func unresolved(repository: GitHubRepositoryID, operationID: String) throws
    -> GitHubDurableUnresolvedMutation
  {
    try GitHubDurableUnresolvedMutation(
      operationID: operationID, kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close)
  }
}

private enum DurableTestError: Error { case failed }

private actor OwnershipTransitionRecorder {
  private(set) var repositories: [GitHubRepositoryID] = []
  func record(_ repositoryID: GitHubRepositoryID) { repositories.append(repositoryID) }
}

private actor SuspendedDurableLoad {
  private let record: GitHubDurableUnresolvedMutation
  private var continuation: CheckedContinuation<Void, Never>?
  private var suspended = false
  private(set) var loadCount = 0

  init(record: GitHubDurableUnresolvedMutation) { self.record = record }

  func load() async throws -> [GitHubDurableUnresolvedMutation] {
    loadCount += 1
    suspended = true
    await withCheckedContinuation { continuation = $0 }
    return [record]
  }

  func waitUntilSuspended() async {
    while !suspended { await Task.yield() }
  }

  func resume() { continuation?.resume() }
}

private actor SuspendedDurableSave {
  private var continuation: CheckedContinuation<Void, Error>?
  private var suspended = false
  private var nextImmediateSuccess = false

  func save(_: GitHubDurableUnresolvedMutation) async throws {
    if nextImmediateSuccess {
      nextImmediateSuccess = false
      return
    }
    suspended = true
    try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func waitUntilSuspended() async {
    while !suspended { await Task.yield() }
  }

  func fail() { continuation?.resume(throwing: DurableTestError.failed) }
  func succeedNext() {
    suspended = false
    continuation = nil
    nextImmediateSuccess = true
  }
}

private actor SuspendedDurableDelete {
  private var continuation: CheckedContinuation<Void, Error>?
  private var suspended = false
  private(set) var deleteCount = 0

  func delete(_: GitHubRepositoryID) async throws {
    deleteCount += 1
    suspended = true
    try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func waitUntilSuspended() async {
    while !suspended { await Task.yield() }
  }

  func resume() { continuation?.resume() }
  func fail() { continuation?.resume(throwing: DurableTestError.failed) }
}

private actor DurableRecorder {
  var records: [GitHubDurableUnresolvedMutation]
  var events: [String] = []
  var loadCount = 0

  init(records: [GitHubDurableUnresolvedMutation] = []) { self.records = records }

  func load() -> [GitHubDurableUnresolvedMutation] {
    loadCount += 1
    return records
  }

  func save(_ record: GitHubDurableUnresolvedMutation) {
    events.append("save:\(record.operationID)")
    records.removeAll { $0.repositoryID == record.repositoryID }
    records.append(record)
  }

  func delete(_ repository: GitHubRepositoryID) {
    events.append("delete:\(repository.nameWithOwner)")
    records.removeAll { $0.repositoryID == repository }
  }
}
