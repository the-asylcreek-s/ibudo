import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@testable import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class GitHubRuntimePersistenceCompositionTests: XCTestCase {
  func testLegacyRootlessReconciliationDoesNotGuessAnEnvironment() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "legacy", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close)
    let state = GitHubStartupCallRecorder(record: record)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      persistence(calls: state, ttl: 120), readers: readers(calls: state))
    await state.waitUntilLoadStarts()
    await state.resumeLoad()
    try await assembly.restoration.value
    let outcome = await assembly.reconcileUnresolved(record)
    XCTAssertNil(outcome)
    let reads = await state.githubReads
    XCTAssertEqual(reads, 0)
    let disposition = await assembly.operationCoordinator.syncDisposition(for: repository)
    XCTAssertEqual(disposition, .reconcile(record))
  }

  func testMetadataPartialSuccessUsesOneMessage() throws {
    for (message, expected) in [
      ("The pull request was created, but some metadata could not be applied.",
       "The pull request was created, but some metadata could not be applied."),
      ("", "The pull request was created, but GitHub did not apply all metadata."),
    ] {
      let result = GitHubProductionWorkflowCoordinator.createDispatchResult(
        outcome: .applied, failure: .ownerMetadataIncomplete(message), formDisposition: .clear)
      XCTAssertEqual(result.dispatchResult, .unavailable(
        ActionUnavailable(reason: expected, diagnosticCode: "github_create_metadata_incomplete")))
    }
  }

  func testUnconfirmedOwnerReceiptKeepsTheFormOnItsRetryPath() {
    let unresolved = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: .unresolved, failure: nil, formDisposition: .retain)
    let result = GitHubProductionWorkflowCoordinator.ownerReceiptPending(unresolved)
    XCTAssertEqual(result.outcome, .unresolved)
    XCTAssertEqual(result.diagnosticCode, GitHubModalCoordinator.ownerReceiptPendingCode)
  }

  func testOwnerMergeBindsFreshPassingChecksAndAdmitsWithoutClickReads() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/widgets")
    let checkout = GitRepositoryID(root: "/repo")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: checkout, repositoryID: repository, contextGeneration: 7)
    let pending = try GitHubCheckSummary(counts: GitHubCheckCounts(pending: 1))
    let passing = try GitHubCheckSummary(counts: GitHubCheckCounts(pass: 1))
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let runner = GitHubProductionMergeRunner(
      recorder: GitHubProductionCleanupRecorder(localResults: []), state: .open,
      passingChecks: true)
    let transport = GitHubQuitOwnerStub(mergeCleanup: 0)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let owner = ServerGitHubService(
      client: try client.pinLocalOwner(handshake), handshake: handshake,
      binding: .init(identity: handshake.cursor.identity, repository: .init(root: checkout.root, token: "repo")),
      rebind: { _ in throw ServerServiceError.staleIdentity })
    let queue = GitOperationQueue()
    let production = GitHubProductionWorkflowCoordinator(
      executor: runner, gitRunner: GitProcessCommandRunner(),
      operationQueue: queue, operationCoordinator: coordinator,
      runCleanup: { _ in fatalError("Unexpected cleanup") },
      focusedRepoStore: GitFocusedRepoRuntimeStore(
        repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
        repositoryMutationService: GitRepositoryMutationService(operationQueue: queue),
        traceRecorder: nil),
      ownerMutation: .init(
        client: { _ in owner }, coordinator: coordinator, reconcile: { _ in }))
    let id = try GitHubPullRequestID(repositoryID: repository, number: 7)
    let summary = try await production.service.pullRequest(id)
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: "target", contextGeneration: 7)
    let mergeAuthority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: 7, baseRefName: "main",
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: binding, currentQuery: nil, pullRequest: summary, createCapability: nil,
      mergeAuthority: mergeAuthority, checks: pending)
    let sheetChecks = await production.mergeSheetChecks(authority)
    XCTAssertEqual(sheetChecks, passing)
    let detail = try GitHubPullRequestDetail(summary: summary, checks: XCTUnwrap(sheetChecks))
    let service = GitHubPullRequestMutationService(
      executor: runner, coordinator: coordinator, readPresentation: { _ in presentation },
      readDetail: production.service.pullRequestDetail, readAuthority: { _ in mergeAuthority },
      ownerMutation: production.ownerMutation)
    production.mergeSessions["form"] = .init(
      service: service, presentation: presentation, authority: mergeAuthority,
      cleanup: .init(
        localRepositoryID: checkout, bindingLocalHead: nil, pullRequestLocalHead: nil,
        pullRequestLocalHeadIsCurrent: false, switchTargets: [:], remoteHead: nil),
      sheetDetail: detail)
    production.modalCoordinator.mergeFormValues["form"] = .init(
      method: .squash, deleteLocalHead: false, deleteRemoteHead: false, switchTarget: nil)
    let beforeClick = await runner.requestCount
    let prepared = await production.prepareMerge(.init(
      targetID: "target", formID: "form", authority: authority))
    let authorization = try XCTUnwrap(prepared)
    XCTAssertEqual(authorization.binding.checks, passing)
    let afterClick = await runner.requestCount
    XCTAssertEqual(afterClick, beforeClick)

    let result = await production.merge(.init(
      targetID: "target", authority: authority, formID: "form", confirmationID: nil,
      authorization: .merge(authorization), operationID: "merge", publishOperationState: {}))
    XCTAssertEqual(result.dispatchResult, .succeeded)
    let ownerRequests = await transport.requests
    XCTAssertEqual(ownerRequests, ["server.info", "github.mutation.begin"])
  }

  func testMergeSheetResolvesRemoteIdentitiesWithoutReadingTrackingRefs() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkout = GitRepositoryID(root: "/repo")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: checkout, repositoryID: repository, contextGeneration: 7)
    let summary = try summary(7, repository)
    let runner = GitHubPresentationRefreshGitRunner(
      fullRef: "refs/heads/topic", objectID: summary.headObjectID)
    let queue = GitOperationQueue()
    let production = GitHubProductionWorkflowCoordinator(
      executor: GitHubProductionMergeRunner(
        recorder: GitHubProductionCleanupRecorder(localResults: []), state: .open),
      gitRunner: runner, operationQueue: queue,
      operationCoordinator: GitHubOperationCoordinator(
        loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in }),
      runCleanup: { _ in fatalError("Unexpected cleanup") },
      focusedRepoStore: GitFocusedRepoRuntimeStore(
        repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
        repositoryMutationService: GitRepositoryMutationService(operationQueue: queue),
        traceRecorder: nil))
    _ = await production.mergeCleanupContext(
      summary: summary, invocation: .init(targetID: "target", authority: .init(
        binding: binding, currentQuery: nil, pullRequest: summary, createCapability: nil)))
    let gitRequests = await runner.requestCount()
    XCTAssertEqual(gitRequests, 2)
  }

  func testQuitCancelsPollingOfAnAdmittedOwnerMutation() async throws {
    let transport = GitHubQuitOwnerStub()
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let owner = ServerGitHubService(
      client: try client.pinLocalOwner(handshake), handshake: handshake,
      binding: .init(identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "repo")),
      rebind: { _ in throw ServerServiceError.staleIdentity })
    let operationCoordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in XCTFail("Swift journal write") },
      deleteUnresolved: { _ in })
    let ownerWorkflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: operationCoordinator, reconcile: { _ in })
    let queue = GitOperationQueue()
    let production = GitHubProductionWorkflowCoordinator(
      executor: GitHubLocalHTTPExecutor(), gitRunner: GitProcessCommandRunner(),
      operationQueue: queue, operationCoordinator: operationCoordinator,
      runCleanup: { _ in fatalError("Unexpected cleanup") },
      focusedRepoStore: GitFocusedRepoRuntimeStore(
        repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
        repositoryMutationService: GitRepositoryMutationService(operationQueue: queue),
        traceRecorder: nil),
      ownerMutation: ownerWorkflow, runtimeProvider: { nil })
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    production.scheduleModalSubmission {
      production.registerModalMutationOperation("quit-owner")
      defer { production.unregisterModalMutationOperation("quit-owner") }
      let status = try? await ownerWorkflow.submit(
        .close(number: 7, .init(
          baseRef: "refs/heads/main", headRepository: "owner/repo",
          head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40)))),
        repository: repository, checkout: GitRepositoryID(root: "/repo"), operationID: "quit-owner")
      XCTAssertEqual(status?.running, true)
    }
    let submission = try XCTUnwrap(production.modalSubmissionTasks.values.first)
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while await !ownerWorkflow.isAdmitted("quit-owner"), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    let terminated = await production.terminatePresentations()
    XCTAssertTrue(terminated)
    await submission.value
    let requests = await transport.requests
    XCTAssertEqual(requests, ["server.info", "github.mutation.begin"])
  }

  func testTerminationBlockedMissingOutcomeRecordsUnresolvedActivity() throws {
    let mapped = GitHubProductionWorkflowCoordinator.createDispatchResult(
      outcome: nil, failure: .persistenceFailed, terminationBlocked: true,
      formDisposition: .retain)
    let store = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let traces = GitHubActivityTraceSink()
    let recorder = GitHubWorkflowActivityRecorder(
      store: store, traceRecorder: RuntimeTraceRecorder(lineSink: traces.enqueue))
    let actionID: ActionID = "github.create_pull_request"
    let operationID = recorder.begin(actionID: actionID,
      context: ActivityEventContext(workspaceTabID: WorkspaceTabID("original-tab"), repoPath: "/repo"),
      displayName: "Pull request #7")

    recorder.finish(
      operationID: operationID, actionID: actionID, outcome: mapped.outcome,
      diagnosticCode: mapped.diagnosticCode)

    let activity = try XCTUnwrap(
      store.recent(limit: 1, filter: ActivityEventFilter(category: .github)).first)
    XCTAssertEqual(mapped.outcome, .unresolved)
    XCTAssertEqual(activity.draft.status, .blocked)
    XCTAssertEqual(activity.draft.summary, "Create pull request: requires reconciliation.")
    XCTAssertEqual(activity.draft.context.repoPath, "/repo")
    XCTAssertEqual(activity.draft.context.workspaceTabID, WorkspaceTabID("original-tab"))
    XCTAssertEqual(activity.draft.metadata["display_name"], .string("Pull request #7"))
    XCTAssertEqual(activity.draft.metadata["result"], .string("unresolved"))
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(#""name":"github.action.unresolved""#)
          && $0.contains(#""diagnostic.code":"github_create_unresolved""#)
      })
  }

  func testStartupConsumesPersistenceRestoresExclusionAndMakesNoGitHubRead() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close)
    let calls = GitHubStartupCallRecorder(record: record)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      persistence(calls: calls, ttl: 120), readers: readers(calls: calls))

    await calls.waitUntilLoadStarts()
    let preRestoreDisposition = await assembly.operationCoordinator.syncDisposition(for: repository)
    XCTAssertEqual(preRestoreDisposition, .startupNotRestored)
    await calls.resumeLoad()
    try await assembly.restoration.value

    let unresolvedLoads = await calls.unresolvedLoads
    let initialGitHubReads = await calls.githubReads
    let configuredCacheTTL = await assembly.repositoryStore.configuredCacheTTL
    let restoredDisposition = await assembly.operationCoordinator.syncDisposition(for: repository)
    XCTAssertEqual(unresolvedLoads, 1)
    XCTAssertEqual(initialGitHubReads, 0)
    XCTAssertEqual(configuredCacheTTL, 120)
    XCTAssertEqual(restoredDisposition, .reconcile(record))
  }

  func testExplicitSyncProjectsCacheThenForcesEveryAuthoritativeReader() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: GitRepositoryID(root: "/repo"), repositoryID: repository,
      contextGeneration: 3)
    let query = try currentQuery(repository)
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: repository, url: URL(string: "https://github.com/base/repo")!,
      defaultBranch: "main")
    let cachedCurrent = try summary(1, repository)
    let runtimeCurrent = try summary(2, repository)
    let cachedList = [try summary(3, repository)]
    let calls = GitHubProductionCacheRecorder(
      metadata: metadata, cachedCurrent: cachedCurrent, runtimeCurrent: runtimeCurrent,
      cachedList: cachedList)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      cachePersistence(calls), readers: cacheReaders(calls))
    await assembly.repositoryStore.bind(binding)
    await assembly.repositoryStore.selectFilter(.closed, for: binding.localRepositoryID)

    let synced = await assembly.repositoryStore.sync(binding: binding, currentQuery: query)
    XCTAssertTrue(synced)

    let model = await assembly.repositoryStore.model(for: binding.localRepositoryID)
    let reads = await calls.reads
    let saves = await calls.saves
    XCTAssertEqual(model?.metadata.value, metadata)
    XCTAssertEqual(model?.current.value, runtimeCurrent)
    XCTAssertEqual(
      model?.lists[GitHubPullRequestListSelection(filter: .closed)]?.value, [])
    XCTAssertEqual(reads, ["metadata", "current", "list"])
    XCTAssertEqual(saves, ["metadata", "current:2", "list"])
  }

  func testTerminationPersistsBeforeCancellationAndRelaunchRestoresWithoutNetwork()
    async throws
  {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "terminated", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repository, number: 7)),
      intendedConsequence: .close)
    let state = GitHubRelaunchState()
    let first = GitHubRuntimePersistenceComposition.makeAssembly(
      relaunchPersistence(state), readers: relaunchReaders(state))
    try await first.restoration.value
    let admission = await first.operationCoordinator.begin(record)
    XCTAssertEqual(admission, .admitted)
    let process = Task {
      await state.record("process-started")
      while !Task.isCancelled { await Task.yield() }
      await state.record("process-cancelled")
    }
    try await state.waitForEvent("process-started")

    try await first.operationCoordinator.terminateStartedMutation(record)
    process.cancel()
    await process.value

    let second = GitHubRuntimePersistenceComposition.makeAssembly(
      relaunchPersistence(state), readers: relaunchReaders(state))
    try await second.restoration.value
    let disposition = await second.operationCoordinator.syncDisposition(for: repository)
    let snapshot = await state.snapshot()
    XCTAssertEqual(disposition, .reconcile(record))
    XCTAssertEqual(snapshot.networkReads, 0)
    XCTAssertEqual(
      snapshot.events,
      ["load", "process-started", "save:terminated", "process-cancelled", "load"])
  }

  func testProductionReconciliationRunsOnlyRemainingCleanupInExactOrder() async throws {
    for completed in [[], [GitHubCleanupStep.switchBranch]] {
      let recorder = GitHubProductionCleanupRecorder(localResults: [true, true])
      let record = try cleanupRecord(completed: completed)
      let persistence = GitHubProductionCleanupPersistence(record)
      let runner = GitHubProductionMergeRunner(recorder: recorder, state: .merged)
      let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
        cleanupPersistence(persistence), executor: runner,
        cleanupLocalAdapter: recorder,
        liveRemoteHead: { head in
          await recorder.record("validate-remote")
          return head
        })
      try await assembly.restoration.value

      let reconciled = await assembly.reconcileUnresolved(record)

      XCTAssertEqual(reconciled, .applied)
      let events = await recorder.events
      XCTAssertEqual(
        events,
        completed.isEmpty
          ? ["switch", "delete-local", "validate-remote", "delete-remote"]
          : ["delete-local", "validate-remote", "delete-remote"])
      let deletedCount = await persistence.deletedCount
      XCTAssertEqual(deletedCount, 1)
      let disposition = await assembly.operationCoordinator.syncDisposition(
        for: record.repositoryID)
      XCTAssertEqual(disposition, .ordinary)
      let remoteEndpoint = await runner.remoteDeleteEndpoint
      XCTAssertEqual(remoteEndpoint, "repos/fork/widgets/git/refs/heads/feature")
    }
  }

  func testProductionAssemblyExposesSameRunCleanupAdapter() async throws {
    let recorder = GitHubProductionCleanupRecorder(localResults: [true, true])
    let record = try cleanupRecord(completed: [])
    let runner = GitHubProductionMergeRunner(recorder: recorder, state: .merged)
    let persistence = GitHubProductionCleanupPersistence(record, initiallyStored: false)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      cleanupPersistence(persistence),
      executor: runner, cleanupLocalAdapter: recorder,
      liveRemoteHead: { head in
        await recorder.record("validate-remote")
        return head
      })
    try await assembly.restoration.value
    let admission = await assembly.operationCoordinator.begin(record)
    XCTAssertEqual(admission, .admitted)

    let progress = await assembly.runCleanup(record)
    let events = await recorder.events

    XCTAssertEqual(progress.progress.completed, record.cleanup?.requested)
    XCTAssertEqual(
      events,
      ["switch", "delete-local", "validate-remote", "delete-remote"])
  }

  func testTerminationAfterLocalCleanupRelaunchesWithOnlyRemoteStepRemaining() async throws {
    let firstRecorder = GitHubProductionCleanupRecorder(localResults: [true, true])
    let record = try cleanupRecord(completed: [])
    let persistence = GitHubProductionCleanupPersistence(record, initiallyStored: false)
    let remoteGate = GitHubCleanupRemoteGate()
    let first = GitHubRuntimePersistenceComposition.makeAssembly(
      cleanupPersistence(persistence),
      executor: GitHubProductionMergeRunner(recorder: firstRecorder, state: .merged),
      cleanupLocalAdapter: firstRecorder,
      liveRemoteHead: { head in await remoteGate.wait(head) })
    try await first.restoration.value
    let admission = await first.operationCoordinator.begin(record)
    XCTAssertEqual(admission, .admitted)

    let cleanup = Task { await first.runCleanup(record) }
    try await remoteGate.waitUntilEntered()
    let storedRecord = await persistence.currentRecord
    let persisted = try XCTUnwrap(storedRecord)
    XCTAssertEqual(
      persisted.cleanup?.completed,
      [.switchBranch, .deleteLocalHead])
    let terminated = try await first.operationCoordinator.terminateStartedMutation(
      operationID: record.operationID)
    XCTAssertEqual(terminated, persisted)
    await remoteGate.release()
    _ = await cleanup.value

    let secondRecorder = GitHubProductionCleanupRecorder(localResults: [])
    let second = GitHubRuntimePersistenceComposition.makeAssembly(
      cleanupPersistence(persistence),
      executor: GitHubProductionMergeRunner(recorder: secondRecorder, state: .merged),
      cleanupLocalAdapter: secondRecorder,
      liveRemoteHead: { head in
        await secondRecorder.record("validate-remote")
        return head
      })
    try await second.restoration.value

    let outcome = await second.reconcileUnresolved(persisted)
    let firstEvents = await firstRecorder.events
    let secondEvents = await secondRecorder.events
    let remainingRecord = await persistence.currentRecord

    XCTAssertEqual(outcome, .applied)
    XCTAssertEqual(firstEvents, ["switch", "delete-local"])
    XCTAssertEqual(secondEvents, ["validate-remote", "delete-remote"])
    XCTAssertNil(remainingRecord)
  }

  func testProductionReconciliationReleasesAppliedPartialCleanup() async throws {
    let recorder = GitHubProductionCleanupRecorder(localResults: [true, false])
    let record = try cleanupRecord(completed: [])
    let persistence = GitHubProductionCleanupPersistence(record)
    let runner = GitHubProductionMergeRunner(recorder: recorder, state: .merged)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      cleanupPersistence(persistence), executor: runner,
      cleanupLocalAdapter: recorder,
      liveRemoteHead: { head in
        await recorder.record("validate-remote")
        return head
      })
    try await assembly.restoration.value

    let reconciled = await assembly.reconcileUnresolved(record)

    XCTAssertEqual(reconciled, .applied)
    let events = await recorder.events
    let deletedCount = await persistence.deletedCount
    let savedRecords = await persistence.saved
    XCTAssertEqual(
      events, ["switch", "delete-local", "validate-remote", "delete-remote"])
    XCTAssertEqual(deletedCount, 1)
    XCTAssertEqual(savedRecords.count, 2)
    XCTAssertEqual(
      savedRecords.last?.cleanup?.completed,
      [.switchBranch, .deleteRemoteHead])
    let disposition = await assembly.operationCoordinator.syncDisposition(
      for: record.repositoryID)
    XCTAssertEqual(disposition, .ordinary)
    let later = try GitHubDurableUnresolvedMutation(
      operationID: "later", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: record.repositoryID, number: 8)),
      intendedConsequence: .close)
    let laterAdmission = await assembly.operationCoordinator.begin(later)
    XCTAssertEqual(laterAdmission, .admitted)
  }

  func testProductionDeferredReconciliationNeverRunsCleanup() async throws {
    let recorder = GitHubProductionCleanupRecorder(localResults: [true, true])
    let record = try deferredRecord()
    let persistence = GitHubProductionCleanupPersistence(record)
    let runner = GitHubProductionMergeRunner(recorder: recorder, state: .open)
    let assembly = GitHubRuntimePersistenceComposition.makeAssembly(
      cleanupPersistence(persistence), executor: runner,
      cleanupLocalAdapter: recorder,
      liveRemoteHead: { head in
        await recorder.record("validate-remote")
        return head
      })
    try await assembly.restoration.value

    let reconciled = await assembly.reconcileUnresolved(record)

    XCTAssertNil(reconciled)
    let events = await recorder.events
    XCTAssertEqual(events, [])
    let disposition = await assembly.operationCoordinator.syncDisposition(
      for: record.repositoryID)
    XCTAssertEqual(disposition, .reconcile(record))
  }

  private func cleanupRecord(completed: [GitHubCleanupStep]) throws
    -> GitHubDurableUnresolvedMutation
  {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/widgets")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    let headOID = try GitObjectID(String(repeating: "a", count: 40))
    let progress = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead],
      completed: completed)
    let head = try GitHubHeadRefIdentity(
      repositoryID: fork, fullRef: "refs/heads/feature", objectID: headOID)
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: headOID),
      switchTarget: GitHubLocalRefIdentity(
        fullRef: "refs/heads/main",
        objectID: GitObjectID(String(repeating: "b", count: 40))),
      remoteHead: head)
    return try GitHubDurableUnresolvedMutation(
      operationID: "production-cleanup-\(completed.count)", kind: .merge,
      target: .merge(GitHubPullRequestID(repositoryID: base, number: 7), head: head),
      intendedConsequence: .merge(.immediate), cleanup: progress,
      cleanupBindings: bindings)
  }

  private func deferredRecord() throws -> GitHubDurableUnresolvedMutation {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/widgets")
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/widgets")
    return try GitHubDurableUnresolvedMutation(
      operationID: "production-deferred", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: base, number: 7),
        head: GitHubHeadRefIdentity(
          repositoryID: fork, fullRef: "refs/heads/feature",
          objectID: GitObjectID(String(repeating: "a", count: 40)))),
      intendedConsequence: .merge(.deferred(method: .squash)), localRepositoryRoot: "/repo")
  }

  private func cleanupPersistence(_ state: GitHubProductionCleanupPersistence)
    -> GitHubPersistenceAdapter
  {
    GitHubPersistenceAdapter(
      cacheTTL: 60,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { await state.load() },
      saveUnresolved: { await state.save($0) },
      deleteUnresolved: { _ in await state.delete() })
  }

  private func persistence(
    calls: GitHubStartupCallRecorder, ttl: TimeInterval
  ) -> GitHubPersistenceAdapter {
    GitHubPersistenceAdapter(
      cacheTTL: ttl,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { await calls.loadUnresolved() },
      saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  private func readers(calls: GitHubStartupCallRecorder) -> GitHubRepositoryReaders {
    GitHubRepositoryReaders(
      metadata: { binding in
        await calls.recordGitHubRead()
        return try GitHubRepositoryMetadata(
          repositoryID: binding.repositoryID,
          url: URL(string: "https://github.com/base/repo")!, defaultBranch: "main")
      },
      current: { _ in
        await calls.recordGitHubRead()
        return nil
      },
      list: { _ in
        await calls.recordGitHubRead()
        return []
      })
  }

  private func currentQuery(_ repository: GitHubRepositoryID) throws
    -> GitHubCurrentBranchQueryIdentity
  {
    let object = try GitObjectID(String(repeating: "a", count: 40))
    return try GitHubCurrentBranchQueryIdentity(
      repositoryID: repository, localFullRef: "refs/heads/topic", localHeadObjectID: object,
      head: GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: "refs/heads/topic", objectID: object),
      generation: 7)
  }

  private func summary(_ number: Int, _ repository: GitHubRepositoryID) throws
    -> GitHubPullRequestSummary
  {
    try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: "PR \(number)",
      state: .open, isDraft: false, baseRefName: "main", headRefName: "topic",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      mergeState: .clean,
      url: URL(string: "https://github.com/base/repo/pull/\(number)")!, updatedAt: Date())
  }

  private func cachePersistence(_ calls: GitHubProductionCacheRecorder)
    -> GitHubPersistenceAdapter
  {
    GitHubPersistenceAdapter(
      cacheTTL: 60,
      loadRepository: { _, _ in await calls.loadMetadata() },
      saveRepository: { _, value in await calls.saveMetadata(value) },
      loadCurrent: { _, _ in await calls.loadCurrent() },
      saveCurrent: { _, _, value in await calls.saveCurrent(value) },
      loadList: { _, _ in await calls.loadList() },
      saveList: { _, _, value in await calls.saveList(value) },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
  }

  private func cacheReaders(_ calls: GitHubProductionCacheRecorder) -> GitHubRepositoryReaders {
    GitHubRepositoryReaders(
      metadata: { _ in try await calls.readMetadata() },
      current: { _ in try await calls.readCurrent() },
      list: { _ in try await calls.readList() })
  }

  private func relaunchPersistence(_ state: GitHubRelaunchState) -> GitHubPersistenceAdapter {
    GitHubPersistenceAdapter(
      cacheTTL: 60,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { await state.load() },
      saveUnresolved: { await state.save($0) },
      deleteUnresolved: { _ in })
  }

  private func relaunchReaders(_ state: GitHubRelaunchState) -> GitHubRepositoryReaders {
    GitHubRepositoryReaders(
      metadata: { _ in
        await state.recordNetworkRead()
        throw GitHubServiceError.malformedOutput
      },
      current: { _ in
        await state.recordNetworkRead()
        return nil
      },
      list: { _ in
        await state.recordNetworkRead()
        return []
      })
  }
}

private final class GitHubActivityTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var lines: [String] { lock.withLock { storage } }

  func enqueue(_ line: String) {
    lock.withLock { storage.append(line) }
  }
}

private actor GitHubProductionCleanupPersistence {
  private var record: GitHubDurableUnresolvedMutation?
  private(set) var saved: [GitHubDurableUnresolvedMutation] = []
  private(set) var deletedCount = 0

  init(_ record: GitHubDurableUnresolvedMutation, initiallyStored: Bool = true) {
    self.record = initiallyStored ? record : nil
  }
  var currentRecord: GitHubDurableUnresolvedMutation? { record }
  func load() -> [GitHubDurableUnresolvedMutation] { record.map { [$0] } ?? [] }
  func save(_ record: GitHubDurableUnresolvedMutation) {
    self.record = record
    saved.append(record)
  }
  func delete() {
    record = nil
    deletedCount += 1
  }
}

private actor GitHubCleanupRemoteGate {
  private var entered = false
  private var released = false

  func wait(_ head: GitHubHeadRefIdentity) async -> GitHubHeadRefIdentity? {
    entered = true
    while !released { await Task.yield() }
    return nil
  }

  func waitUntilEntered() async throws {
    try await waitForGitTest("cleanup remote gate to be entered") { entered }
  }

  func release() { released = true }
}

private actor GitHubProductionCleanupRecorder: GitHubMergeCleanupLocalAdapting {
  private var localResults: [Bool]
  private(set) var events: [String] = []

  init(localResults: [Bool]) { self.localResults = localResults }
  func record(_ event: String) { events.append(event) }
  func switchBranch(
    repositoryID _: GitRepositoryID, target _: GitHubLocalRefIdentity,
    remote _: GitHubMergeSwitchRemote?,
    operationID _: String
  ) -> GitHubMergeCleanupStepResult {
    events.append("switch")
    return result(for: .switchBranch)
  }
  func deleteBranch(
    repositoryID _: GitRepositoryID, target _: GitHubLocalRefIdentity,
    operationID _: String
  ) -> GitHubMergeCleanupStepResult {
    events.append("delete-local")
    return result(for: .deleteLocalHead)
  }

  private func result(for step: GitHubCleanupStep) -> GitHubMergeCleanupStepResult {
    let succeeded = localResults.isEmpty ? false : localResults.removeFirst()
    return GitHubMergeCleanupStepResult(
      step: step, status: succeeded ? .completed : .failed,
      message: succeeded ? nil : "Test cleanup failure.",
      diagnosticCode: succeeded ? nil : "test_cleanup_failed")
  }
}

private actor GitHubProductionMergeRunner: GitHubHTTPExecuting {
  enum PullRequestState { case merged, open }
  private let recorder: GitHubProductionCleanupRecorder
  private let state: PullRequestState
  private let passingChecks: Bool
  private(set) var remoteDeleteEndpoint: String?
  private(set) var requestCount = 0

  init(
    recorder: GitHubProductionCleanupRecorder, state: PullRequestState, passingChecks: Bool = false
  ) {
    self.recorder = recorder
    self.state = state
    self.passingChecks = passingChecks
  }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    requestCount += 1
    let query = String(data: request.body ?? Data(), encoding: .utf8) ?? ""
    if query.contains("commits(last:1)") {
      guard passingChecks else { return success(GitHubHTTPTestPayload.emptyChecks) }
      return success(GitHubHTTPTestPayload.emptyChecks.replacingOccurrences(
        of: #""statusCheckRollup":null"#,
        with: """
          "statusCheckRollup":{"contexts":{"pageInfo":{"hasNextPage":false},"nodes":[
          {"__typename":"StatusContext","context":"build","state":"SUCCESS"}]}}
          """))
    }
    if query.contains("pullRequest(number:") {
      return success(GitHubHTTPTestPayload.wrap(pullRequestJSON, kind: .pullRequestDetail))
    }
    if request.method == .delete {
      remoteDeleteEndpoint = request.path
      await recorder.record("delete-remote")
      return success("")
    }
    return GitHubHTTPResult(statusCode: 403)
  }

  private var pullRequestJSON: String {
    let wireState = state == .merged ? "MERGED" : "OPEN"
    return """
      {"number":7,"title":"Merged","state":"\(wireState)","isDraft":false,
      "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
      "headRepository":{"nameWithOwner":"fork/widgets","url":"https://github.com/fork/widgets"},
      "isCrossRepository":true,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN",
      "url":"https://github.com/base/widgets/pull/7","updatedAt":"2026-08-01T00:00:00Z"}
      """
  }

  private func success(_ value: String) -> GitHubHTTPResult {
    GitHubHTTPResult(body: Data(value.utf8), statusCode: 200)
  }
}

private actor GitHubRelaunchState {
  private var records: [GitHubDurableUnresolvedMutation] = []
  private(set) var events: [String] = []
  private(set) var networkReads = 0

  func load() -> [GitHubDurableUnresolvedMutation] {
    events.append("load")
    return records
  }

  func save(_ record: GitHubDurableUnresolvedMutation) {
    events.append("save:\(record.operationID)")
    records = [record]
  }

  func record(_ event: String) { events.append(event) }
  func recordNetworkRead() { networkReads += 1 }

  func waitForEvent(_ event: String) async throws {
    try await waitForGitTest("event \(event)") { events.contains(event) }
  }

  func snapshot() -> (events: [String], networkReads: Int) {
    (events, networkReads)
  }
}

private actor GitHubStartupCallRecorder {
  let record: GitHubDurableUnresolvedMutation
  private(set) var unresolvedLoads = 0
  private(set) var githubReads = 0
  private var loadContinuation: CheckedContinuation<Void, Never>?
  private var loadStartWaiters: [CheckedContinuation<Void, Never>] = []

  init(record: GitHubDurableUnresolvedMutation) { self.record = record }

  func loadUnresolved() async -> [GitHubDurableUnresolvedMutation] {
    unresolvedLoads += 1
    let waiters = loadStartWaiters
    loadStartWaiters.removeAll()
    waiters.forEach { $0.resume() }
    await withCheckedContinuation { loadContinuation = $0 }
    return [record]
  }

  func waitUntilLoadStarts() async {
    if unresolvedLoads > 0 { return }
    await withCheckedContinuation { loadStartWaiters.append($0) }
  }

  func resumeLoad() {
    loadContinuation?.resume()
    loadContinuation = nil
  }

  func recordGitHubRead() { githubReads += 1 }
}

private actor GitHubProductionCacheRecorder {
  let metadata: GitHubRepositoryMetadata
  let cachedCurrent: GitHubPullRequestSummary
  let runtimeCurrent: GitHubPullRequestSummary
  let cachedList: [GitHubPullRequestSummary]
  private(set) var reads: [String] = []
  private(set) var saves: [String] = []

  init(
    metadata: GitHubRepositoryMetadata, cachedCurrent: GitHubPullRequestSummary,
    runtimeCurrent: GitHubPullRequestSummary, cachedList: [GitHubPullRequestSummary]
  ) {
    self.metadata = metadata
    self.cachedCurrent = cachedCurrent
    self.runtimeCurrent = runtimeCurrent
    self.cachedList = cachedList
  }

  func loadMetadata() -> GitHubCachedProjection<GitHubRepositoryMetadata> {
    GitHubCachedProjection(value: metadata, freshness: .fresh)
  }

  func loadCurrent() -> GitHubCachedProjection<GitHubPullRequestSummary?> {
    GitHubCachedProjection(value: cachedCurrent, freshness: .stale)
  }

  func loadList() -> GitHubCachedProjection<[GitHubPullRequestSummary]> {
    GitHubCachedProjection(value: cachedList, freshness: .fresh)
  }

  func readMetadata() throws -> GitHubRepositoryMetadata {
    reads.append("metadata")
    return metadata
  }

  func readCurrent() throws -> GitHubPullRequestSummary? {
    reads.append("current")
    return runtimeCurrent
  }

  func readList() throws -> [GitHubPullRequestSummary] {
    reads.append("list")
    return []
  }

  func saveMetadata(_: GitHubRepositoryMetadata) { saves.append("metadata") }
  func saveCurrent(_ value: GitHubPullRequestSummary?) {
    saves.append("current:\(value?.id.number ?? 0)")
  }
  func saveList(_: [GitHubPullRequestSummary]) { saves.append("list") }
}


actor GitHubQuitOwnerStub: ServerServiceTransport {
  private(set) var requests: [String] = []
  private let mergeCleanup: UInt8?

  init(mergeCleanup: UInt8? = nil) { self.mergeCleanup = mergeCleanup }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(frame["service"] as? [String: Any])
    let method = try XCTUnwrap(service["method"] as? String)
    requests.append(method)
    let result: [String: Any]
    switch method {
    case "server.info":
      result = [
        "hostname": "fixture", "home": "/home", "os": "darwin",
        "directOwnerGUI": true, "serverOwnedStorage": true,
        "methods": [
          "github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
          "github.mutation.recover", "github.mutation.listUnfinished",
        ],
      ]
    case "github.mutation.begin" where mergeCleanup != nil:
      result = [
        "operationID": "merge", "kind": "merge", "phase": "terminal", "revision": 2,
        "running": false, "published": false, "cleanupCompleted": mergeCleanup ?? 0,
        "result": ["outcome": "applied", "pullRequestNumber": 12],
      ]
    case "github.mutation.listUnfinished":
      result = ["operations": []]
    case "github.mutation.begin":
      result = [
        "operationID": "quit-owner", "kind": "close", "phase": "dispatch", "revision": 2,
        "running": true, "published": false, "cleanupCompleted": 0,
      ]
    default:
      throw ServerServiceError.disconnected
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service", "service": [
        "version": 1, "id": try XCTUnwrap(service["id"]), "revision": 2,
        "identity": ["serverID": "fixture", "epoch": "epoch"], "result": result,
      ],
    ])
  }
}
