import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubMutationReconciliationSwiftPMTests additional evidence")
struct GitHubMutationReconciliationSwiftPMTestsAdditional {
  @Test(arguments: ["applied", "notApplied", "unresolved"])
  func reconcileClassifiesExactRestoredCloseRecord(_ classification: String) async throws {
    let fixture = try GitHubMutationFixture()
    let record = try closeRecord(fixture: fixture, operationID: "restored-close")
    let persistence = ReconciliationPersistence(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() },
      saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let outcomes: [GitHubDetailOutcomeSequence.Outcome]
    switch classification {
    case "applied": outcomes = [.detail(try fixture.detail(state: .closed))]
    case "notApplied": outcomes = [.detail(try fixture.detail())]
    default: outcomes = [.unavailable]
    }
    let details = GitHubDetailOutcomeSequence(outcomes)
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { try await details.next($0) },
      readAuthority: unavailableReconciliationAuthority)

    let result = await service.reconcile(record)

    let expected: GitHubMutationOutcome =
      switch classification {
      case "applied": .applied
      case "notApplied": .notApplied
      default: .unresolved
      }
    #expect(result.outcome == expected)
    if expected == .unresolved {
      #expect(await persistence.events.isEmpty)
      #expect(await coordinator.syncDisposition(for: fixture.repository) == .reconcile(record))
    } else {
      #expect(await persistence.events == ["delete"])
      #expect(await coordinator.syncDisposition(for: fixture.repository) == .ordinary)
    }
  }

  @Test
  func reconcileRejectsWrongRecordAndRetainsExactRestoredOperation() async throws {
    let fixture = try GitHubMutationFixture()
    let restored = try closeRecord(fixture: fixture, operationID: "restored")
    let wrong = try closeRecord(fixture: fixture, operationID: "wrong")
    let persistence = ReconciliationPersistence(record: restored)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() }, saveUnresolved: { _ in },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { _ in try fixture.detail(state: .closed) },
      readAuthority: unavailableReconciliationAuthority)

    let result = await service.reconcile(wrong)

    #expect(result.failure == .operationExcluded)
    #expect(result.terminationBlocked)
    #expect(await persistence.events.isEmpty)
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .reconcile(restored))
  }

  @Test
  func persistenceDeletesBeforeReopeningMutationAdmission() async throws {
    let fixture = try GitHubMutationFixture()
    let restored = try closeRecord(fixture: fixture, operationID: "restored")
    let replacement = try closeRecord(fixture: fixture, operationID: "replacement")
    let persistence = ReconciliationPersistence(record: restored, suspendDelete: true)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() }, saveUnresolved: { _ in },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { _ in try fixture.detail(state: .closed) },
      readAuthority: unavailableReconciliationAuthority)

    let reconciliation = Task { await service.reconcile(restored) }
    await persistence.waitUntilDeleteStarts()
    #expect(await coordinator.begin(replacement) == .excluded)
    await persistence.resumeDelete()
    #expect(await reconciliation.value.outcome == .applied)
    #expect(await coordinator.begin(replacement) == .admitted)
  }

  @Test
  func explicitSyncReconcilesExactRestoredOperationBeforeOrdinaryWork() async throws {
    let fixture = try GitHubMutationFixture()
    let record = try closeRecord(fixture: fixture, operationID: "sync-first")
    let events = ReconciliationEventRecorder()
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [record] }, saveUnresolved: { _ in },
      deleteUnresolved: { _ in await events.record("delete") })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { _ in
        await events.record("reconcile")
        return try fixture.detail(state: .closed)
      },
      readAuthority: unavailableReconciliationAuthority,
      refresh: { _ in await events.record("refresh") })

    let disposition = await coordinator.syncDisposition(for: fixture.repository)
    guard case .reconcile(let exact) = disposition else {
      Issue.record("Sync did not return the restored operation")
      return
    }
    #expect(exact == record)
    #expect(await service.reconcile(exact).outcome == .applied)
    await events.record("ordinary")

    #expect(await events.values == ["reconcile", "delete", "refresh", "ordinary"])
  }

  @Test(arguments: [true, false])
  func appliedReconciliationOffersOnlyPersistedRemainingCleanupAndRefusesDrift(
    _ bindingsStillValid: Bool
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let progress = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead],
      completed: [.switchBranch])
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: fixture.localOID),
      switchTarget: GitHubLocalRefIdentity(
        fullRef: "refs/heads/main", objectID: fixture.headOID),
      remoteHead: GitHubHeadRefIdentity(
        repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
        objectID: fixture.headOID))
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored-merge", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7),
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: progress,
      cleanupBindings: bindings)
    let persistence = ReconciliationPersistence(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() },
      saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let localCleanup = RecordingCleanupLocalAdapter(results: [true])
    let remoteRunner = RecordingGitHubRunner([.success()])
    let expectedRemote = try #require(bindings.remoteHead)
    let movedRemote = try GitHubHeadRefIdentity(
      repositoryID: expectedRemote.repositoryID, fullRef: expectedRemote.fullRef,
      objectID: GitObjectID(String(repeating: "c", count: 40)))
    #expect(movedRemote != expectedRemote)
    let cleanup = GitHubMergeCleanupService(
      executor: remoteRunner, localAdapter: localCleanup,
      liveRemoteHead: { _ in bindingsStillValid ? expectedRemote : movedRemote })
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { _ in try fixture.detail(state: .merged) },
      readAuthority: unavailableReconciliationAuthority,
      runCleanup: { await cleanup.run($0) })

    let result = await service.reconcile(record)

    #expect(result.outcome == .applied)
    #expect(await localCleanup.calls == [.deleteLocalHead])
    #expect(await remoteRunner.requests.count == (bindingsStillValid ? 1 : 0))
    #expect(
      result.cleanup?.completed
        == (bindingsStillValid
          ? [.switchBranch, .deleteLocalHead, .deleteRemoteHead]
          : [.switchBranch, .deleteLocalHead]))
    #expect(!result.terminationBlocked)
    #expect(await persistence.events == ["save", "delete"])
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .ordinary)
    let later = try fixture.closeRecord(operationID: "after-partial-cleanup")
    #expect(await coordinator.begin(later) == .admitted)
  }

  @Test(arguments: ["repository", "ref", "oid"])
  func authoritativeRestoredMergeHeadDriftIsNotAppliedAndSuppressesCleanup(
    _ drift: String
  ) async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBindingWithCleanup()
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored-head-drift", kind: .merge,
      target: .merge(
        binding.presentation.pullRequestID,
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: binding.cleanup,
      cleanupBindings: binding.cleanupBindings)
    let persistence = ReconciliationPersistence(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() },
      saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let cleanup = GitHubCleanupRecorder()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in binding.presentation },
      readDetail: { _ in try fixture.detailWithHeadDrift(drift, state: .merged) },
      readAuthority: unavailableReconciliationAuthority,
      runCleanup: { await cleanup.run($0) })

    let result = await service.reconcile(record)

    #expect(result.outcome == .notApplied)
    #expect(!result.terminationBlocked)
    #expect(await cleanup.records.isEmpty)
    #expect(await persistence.events == ["delete"])
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .ordinary)
  }

  @Test
  func restoredDeferredQueueMethodDriftIsAuthoritativelyNotApplied() async throws {
    let fixture = try GitHubMutationFixture()
    let head = try GitHubHeadRefIdentity(
      repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
      objectID: fixture.headOID)
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored-method-drift", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7), head: head),
      intendedConsequence: .merge(.deferred(method: .squash)))
    let persistence = ReconciliationPersistence(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() },
      saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let live = try fixture.queueAuthority(
      method: .rebase, capability: .alreadyQueued, entry: nil,
      autoMergeRequest: GitHubAutoMergeRequest(method: .rebase))
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { _ in try fixture.detail(checkStatus: .pending) },
      readAuthority: { _ in live })

    let result = await service.reconcile(record)

    #expect(result.outcome == .notApplied)
    #expect(!result.terminationBlocked)
    #expect(await persistence.events == ["delete"])
  }

  @Test
  func unavailableRestoredMergeHeadTruthRemainsUnresolved() async throws {
    let fixture = try GitHubMutationFixture()
    let head = try GitHubHeadRefIdentity(
      repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
      objectID: fixture.headOID)
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored-head-unavailable", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7), head: head),
      intendedConsequence: .merge(.immediate))
    let persistence = ReconciliationPersistence(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() }, saveUnresolved: { _ in },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in try fixture.presentation() },
      readDetail: { _ in throw GitHubServiceError.malformedOutput },
      readAuthority: unavailableReconciliationAuthority)

    let result = await service.reconcile(record)

    #expect(result.outcome == .unresolved)
    #expect(result.terminationBlocked)
    #expect(await persistence.events.isEmpty)
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .reconcile(record))
  }

  @Test
  func restoredCleanupRetainsSameRepositoryExclusionUntilCleanupAndDeleteStop() async throws {
    let fixture = try GitHubMutationFixture()
    let binding = try fixture.mergeBindingWithCleanup()
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored-cleanup-suspended", kind: .merge,
      target: .merge(
        binding.presentation.pullRequestID,
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: binding.cleanup,
      cleanupBindings: binding.cleanupBindings)
    let persistence = ReconciliationPersistence(record: record)
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { await persistence.load() },
      saveUnresolved: { await persistence.save($0) },
      deleteUnresolved: { await persistence.delete($0) })
    try await coordinator.restoreUnresolved()
    let gate = GitHubAsyncGate()
    let service = GitHubPullRequestMutationService(
      executor: RecordingGitHubRunner([]), coordinator: coordinator,
      readPresentation: { _ in binding.presentation },
      readDetail: { _ in try fixture.detail(state: .merged) },
      readAuthority: unavailableReconciliationAuthority,
      runCleanup: { cleanupRecord in
        await gate.wait()
        let progress = try! GitHubMergeCleanupProgress(
          requested: cleanupRecord.cleanup!.requested, completed: [])
        return GitHubMergeCleanupReport(progress: progress, steps: [])
      })
    let reconciliation = Task { await service.reconcile(record) }
    await gate.waitUntilEntered()

    let sameRepository = try fixture.closeRecord(operationID: "same-repository")
    let otherRepository = try fixture.closeRecord(
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/other"),
      operationID: "other-repository")
    #expect(await coordinator.begin(sameRepository) == .excluded)
    #expect(await coordinator.syncDisposition(for: fixture.repository) == .refusedActiveMutation)
    #expect(await coordinator.begin(otherRepository) == .admitted)

    await gate.open()
    let result = await reconciliation.value
    #expect(result.outcome == .applied)
    #expect(result.cleanup?.completed.isEmpty == true)
    #expect(!result.terminationBlocked)
    #expect(await persistence.events == ["delete"])
    #expect(await coordinator.begin(sameRepository) == .admitted)
  }

  private func closeRecord(fixture: GitHubMutationFixture, operationID: String) throws
    -> GitHubDurableUnresolvedMutation
  {
    try GitHubDurableUnresolvedMutation(
      operationID: operationID, kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: fixture.repository, number: 7)),
      intendedConsequence: .close)
  }
}

private actor ReconciliationPersistence {
  private var record: GitHubDurableUnresolvedMutation
  private let suspendDelete: Bool
  private var deleteContinuation: CheckedContinuation<Void, Never>?
  private var deleteStarted = false
  private(set) var events: [String] = []

  init(record: GitHubDurableUnresolvedMutation, suspendDelete: Bool = false) {
    self.record = record
    self.suspendDelete = suspendDelete
  }

  func load() -> [GitHubDurableUnresolvedMutation] { [record] }

  func save(_ record: GitHubDurableUnresolvedMutation) {
    self.record = record
    events.append("save")
  }

  func delete(_: GitHubRepositoryID) async {
    deleteStarted = true
    if suspendDelete {
      await withCheckedContinuation { deleteContinuation = $0 }
    }
    events.append("delete")
  }

  func waitUntilDeleteStarts() async {
    while !deleteStarted { await Task.yield() }
  }

  func resumeDelete() {
    deleteContinuation?.resume()
    deleteContinuation = nil
  }
}

private actor ReconciliationEventRecorder {
  private(set) var values: [String] = []
  func record(_ value: String) { values.append(value) }
}

private let unavailableReconciliationAuthority:
  @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestMergeAuthority = { _ in
    throw GitHubServiceError.mergeQueueAuthorityUnavailable
  }
