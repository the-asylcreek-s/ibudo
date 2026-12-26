import Foundation
import IbudoCommands
import IbudoDiagnostics
@testable import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoCore

extension GitRepositoryExecutionRuntimeTests {
  func testCloseReceiptExpiresCachedOpenAllAndCurrentBranchAcrossCheckouts() async throws {
    let persistence = GitHubRuntimePersistenceComposition.make(
      nil, try StorageTestFixture.migratedDatabase(), installationID: "fixture")
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkout = GitRepositoryID(root: "/repo")
    let otherCheckout = GitRepositoryID(root: "/another-checkout")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: checkout, repositoryID: repository, contextGeneration: 1)
    let open = try RuntimeLaunchBootstrapGitHubTests.pullRequest(repositoryID: repository)
    let closed = try RuntimeLaunchBootstrapGitHubTests.pullRequest(
      repositoryID: repository, state: .closed)
    let current = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repository, localFullRef: "refs/heads/feature", localHeadObjectID: open.headObjectID,
      head: GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: "refs/heads/feature", objectID: open.headObjectID),
      generation: 1)
    let openQuery = try GitHubPullRequestListQuery(
      repositoryID: repository, filter: .open, generation: 1)
    let allQuery = try GitHubPullRequestListQuery(
      repositoryID: repository, filter: .all, generation: 1)
    for root in [checkout, otherCheckout] {
      try await persistence.saveList(root, openQuery, [open])
      try await persistence.saveList(root, allQuery, [open])
      try await persistence.saveCurrent(root, current, open)
    }
    let unrelated = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/unrelated")
    let unrelatedList = try GitHubPullRequestListQuery(
      repositoryID: unrelated, filter: .all, generation: 1)
    try await persistence.saveList(checkout, unrelatedList, [])
    let probe = GitHubListQueryProbe(result: [closed])
    let store = GitHubRepositoryStore(readers: .init(
      metadata: { _ in throw GitHubServiceError.repositoryUnresolved },
      current: { _ in nil }, list: { await probe.read($0) }), persistence: persistence)
    await store.bind(binding)
    let beforeClose = await store.projectListCache(binding: binding, query: openQuery)
    guard case .started = beforeClose else {
      return XCTFail("A saved list must still be re-read, got \(beforeClose)")
    }

    await store.invalidateMutationProjections(binding: binding, pullRequestID: open.id)
    _ = await store.selectList(allQuery.selection, for: checkout)
    let allStart = await store.projectListCache(binding: binding, query: allQuery)
    let beforeRefresh = await store.model(for: checkout)
    XCTAssertNil(beforeRefresh?.lists[allQuery.selection]?.value)
    if case .started(let token) = allStart {
      let accepted = await store.refreshList(binding: binding, query: allQuery, token: token)
      XCTAssertTrue(accepted)
    } else {
      XCTFail("All must refresh after a close receipt, got \(allStart)")
    }
    let afterRefresh = await store.model(for: checkout)
    XCTAssertEqual(afterRefresh?.lists[allQuery.selection]?.value, [closed])
    let reads = await probe.readCount()
    XCTAssertEqual(reads, 1)

    let cachedOpen = try await persistence.loadList(checkout, openQuery)
    let cachedCurrent = try await persistence.loadCurrent(checkout, current)
    let cachedOtherCheckout = try await persistence.loadList(otherCheckout, allQuery)
    let unrelatedCache = try await persistence.loadList(checkout, unrelatedList)
    XCTAssertNil(cachedOpen)
    XCTAssertNil(cachedCurrent)
    XCTAssertNil(cachedOtherCheckout)
    XCTAssertEqual(unrelatedCache?.freshness, .fresh)
  }

  func testRecoveredCloseExpiresCachedAllFilter() async throws {
    try await assertOwnerCloseCompletionExpiresAll(watcher: false)
  }

  func testWatchedCloseExpiresCachedAllFilter() async throws {
    try await assertOwnerCloseCompletionExpiresAll(watcher: true)
  }

  private func assertOwnerCloseCompletionExpiresAll(watcher: Bool) async throws {
    let persistence = GitHubRuntimePersistenceComposition.make(
      nil, try StorageTestFixture.migratedDatabase(), installationID: "fixture")
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkout = GitRepositoryID(root: "/repo")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: checkout, repositoryID: repository, contextGeneration: 1)
    let open = try RuntimeLaunchBootstrapGitHubTests.pullRequest(repositoryID: repository)
    let closed = try RuntimeLaunchBootstrapGitHubTests.pullRequest(
      repositoryID: repository, state: .closed)
    let openQuery = try GitHubPullRequestListQuery(
      repositoryID: repository, filter: .open, generation: 1)
    let allQuery = try GitHubPullRequestListQuery(
      repositoryID: repository, filter: .all, generation: 1)
    try await persistence.saveList(checkout, openQuery, [open])
    try await persistence.saveList(checkout, allQuery, [open])
    let probe = GitHubListQueryProbe(result: [closed])
    let store = GitHubRepositoryStore(readers: .init(
      metadata: { _ in
        try GitHubRepositoryMetadata(
          repositoryID: repository,
          url: URL(string: "https://github.com/owner/repository")!, defaultBranch: "main")
      },
      current: { _ in nil },
      list: { query in query.selection.filter == .all ? await probe.read(query) : [] }),
      persistence: persistence)
    await store.bind(binding)
    _ = await store.projectListCache(binding: binding, query: allQuery)
    _ = await store.projectListCache(binding: binding, query: openQuery)
    let held = await store.model(for: checkout)?.lists[allQuery.selection]?.value
    XCTAssertEqual(held, [open])

    let operations = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let transport = OwnerCloseCompletionStub(watcher: watcher)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let owner = ServerGitHubService(
      client: try client.pinLocalOwner(handshake), handshake: handshake,
      binding: .init(identity: handshake.cursor.identity, repository: .init(root: checkout.root, token: "repo")),
      rebind: { _ in throw ServerServiceError.staleIdentity })
    let workflow = GitHubWorkflowCoordinator(
      repositoryStore: store,
      focusedRepoStore: GitFocusedRepoRuntimeStore(
        repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
        repositoryMutationService: GitRepositoryMutationService(operationQueue: GitOperationQueue()),
        traceRecorder: nil),
      operationCoordinator: operations, restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: nil, traceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      ownerMutation: .init(client: { _ in owner }, coordinator: operations, reconcile: { _ in }),
      executorReference: GitHubWorkflowExecutorReference(),
      browserHandoff: { fatalError("Unexpected browser handoff") })
    let targetID = "target"
    workflow.targets[targetID] = .init(
      id: targetID, localRepositoryID: checkout, contextGeneration: 1, workspaceTabID: "tab",
      binding: binding, currentQuery: nil, pullRequest: nil, localFullRef: nil,
      localHeadObjectID: nil, workingTreeDirty: false, publishedUpstream: nil, slice: .repository)
    workflow.localTargets["tab"] = targetID
    workflow.readyTargetIDs.insert(targetID)
    if watcher {
      await workflow.refreshOwnerOperations(checkout: checkout)
      let watch = try XCTUnwrap(workflow.ownerOperationWatches[checkout])
      await watch.value
      XCTAssertEqual(workflow.ownerUnfinished[checkout]?.count, 0)
    } else {
      let recovered = await workflow.recoverOwnerOperations(checkout: checkout)
      XCTAssertTrue(recovered)
    }
    let recoveryCalls = await transport.recoveryCalls
    XCTAssertEqual(recoveryCalls, watcher ? 0 : 1)

    // A watched operation ends without naming its pull request, so its row is only old, not wrong.
    let beforeReread = await store.model(for: checkout)?.lists[allQuery.selection]?.value
    XCTAssertEqual(beforeReread, watcher ? [open] : [])

    let selection = await workflow.selectPullRequestList(
      targetID: targetID, filter: .all, showsCurrentBranch: false)
    XCTAssertEqual(selection, .succeeded)
    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      let rows = await store.model(for: checkout)?.lists[allQuery.selection]?.value
      if rows == [closed] { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let reads = await probe.readCount()
    let rows = await store.model(for: checkout)?.lists[allQuery.selection]?.value
    XCTAssertEqual(reads, 1)
    XCTAssertEqual(rows, [closed])
  }

  func testOwnerMergeReturnsWhileCheckAndLocalRefreshAreBlocked() async throws {
    try await assertOwnerMergeCompletesWithPendingRefreshes(localCleanup: true)
  }

  func testOwnerMergeSkipsLocalRefreshWhenOnlyRemoteCleanupRan() async throws {
    try await assertOwnerMergeCompletesWithPendingRefreshes(localCleanup: false)
  }

  private func assertOwnerMergeCompletesWithPendingRefreshes(localCleanup: Bool) async throws {
    let remaining = try RuntimeLaunchBootstrapGitHubTests.pullRequest(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository"),
      number: 13)
    let checkGate = GitHubRefreshGate()
    let localGate = GitHubRefreshGate()
    let fixture = try await ownerMergeFixture(
      server: GitHubQuitOwnerStub(mergeCleanup: localCleanup ? 2 : 4), localCleanup: localCleanup,
      list: { [remaining] }, beforeChecks: { await checkGate.pause() },
      beforeLocalRefresh: { await localGate.pause() })
    defer { fixture.model.close() }

    var result: GitActionResult?
    let dispatch = Task { result = try await fixture.merge().dispatchResult }
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
      let localReady = await localGate.calls > 0 || !localCleanup
      if result != nil, await checkGate.calls > 0, localReady { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(result, .succeeded)
    let projections = await fixture.store.model(for: fixture.binding.localRepositoryID)
    XCTAssertEqual(projections?.lists[.initial]?.value, [remaining])
    let checksStarted = await checkGate.calls
    let localStarted = await localGate.calls
    XCTAssertEqual(checksStarted, 1)
    XCTAssertEqual(localStarted, localCleanup ? 1 : 0)
    if localCleanup {
      // Separate GitHub contexts, so a timeout in one can't cancel the other.
      let checksScope = await checkGate.scope
      let localScope = await localGate.scope
      XCTAssertNotNil(checksScope)
      XCTAssertNotNil(localScope)
      XCTAssertFalse(checksScope === localScope)
    }

    await checkGate.release()
    await localGate.release()
    try await dispatch.value
    for task in Array(fixture.production.presentationTasks.values) { await task.value }
  }

  /// Nothing changed, so the pull request stays listed and marked as the current one, even when
  /// GitHub cannot be read after the refusal.
  func testRefusedOwnerMergeKeepsThePullRequestForAnotherTry() async throws {
    let fixture = try await ownerMergeFixture(
      server: GitHubQuitOwnerStub(mergeCleanup: 0, mergeOutcome: "not_applied"),
      localCleanup: false, list: { throw GitHubServiceError.unreachable })
    defer { fixture.model.close() }
    let summary = fixture.summary
    let query = try GitHubCurrentBranchQueryIdentity(
      repositoryID: summary.id.repositoryID, localFullRef: "refs/heads/feature",
      localHeadObjectID: XCTUnwrap(summary.headObjectID),
      head: GitHubHeadRefIdentity(
        repositoryID: summary.id.repositoryID, fullRef: "refs/heads/feature",
        objectID: summary.headObjectID),
      generation: fixture.binding.contextGeneration)
    let token = await fixture.store.beginCurrentRead(binding: fixture.binding, query: query)
    _ = await fixture.store.acceptCurrent(summary, for: try XCTUnwrap(token), source: .runtime)

    for _ in 1...2 {
      let refused = try await fixture.merge()
      XCTAssertEqual(refused.outcome, .notApplied)
      for task in Array(fixture.production.presentationTasks.values) { await task.value }
      let held = await fixture.store.model(for: fixture.binding.localRepositoryID)
      XCTAssertEqual(held?.lists[.initial]?.value, [summary])
      XCTAssertEqual(held?.current.value, summary)
    }
  }

  private struct OwnerMergeFixture {
    let store: GitHubRepositoryStore
    let model: GitFocusedRepoRuntimeModel
    let binding: GitHubRepositoryBinding
    let summary: GitHubPullRequestSummary
    let authority: GitHubWorkflowCoordinator.WorkflowAuthority
    let workflow: GitHubWorkflowCoordinator
    let production: GitHubProductionWorkflowCoordinator

    @MainActor
    func merge() async throws -> GitHubWorkflowCoordinator.WorkflowMutationResult {
      let prepared = try await production.prepareMerge(.init(
        targetID: "target", formID: "form", authority: authority))
      return await production.merge(.init(
        targetID: "target", authority: authority, formID: "form", confirmationID: nil,
        authorization: .merge(try XCTUnwrap(prepared)), operationID: "merge",
        publishOperationState: {}))
    }
  }

  /// An open merge form in a local checkout, whose merges go through `server`.
  private func ownerMergeFixture(
    server: GitHubQuitOwnerStub, localCleanup: Bool,
    list: @escaping @Sendable () async throws -> [GitHubPullRequestSummary],
    beforeChecks: @escaping @Sendable () async -> Void = {},
    beforeLocalRefresh: @escaping @Sendable () async -> Void = {}
  ) async throws -> OwnerMergeFixture {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkout = GitRepositoryID(root: "/repo")
    let summary = try RuntimeLaunchBootstrapGitHubTests.pullRequest(repositoryID: repository)
    let checks = try GitHubCheckSummary(
      counts: GitHubCheckCounts(), headObjectID: summary.headObjectID, mergeState: .clean)
    let repositoryStore = GitHubRepositoryStore(readers: .init(
      metadata: { _ in throw GitHubServiceError.repositoryUnresolved },
      current: { _ in nil }, list: { _ in try await list() },
      checks: { _ in await beforeChecks(); return checks }))
    let operationCoordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let queue = GitOperationQueue()
    let focused = GitFocusedRepoRuntimeStore(
      repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
      repositoryMutationService: GitRepositoryMutationService(operationQueue: queue), traceRecorder: nil)
    let model = GitFocusedRepoRuntimeModel(
      workspaceID: "workspace", workspaceTabID: "tab",
      resolver: { path, _ in .resolved(root: path, originalPath: path, pathKind: .repositoryRoot) },
      cacheLookup: { _ in nil }, refresher: { _ in fatalError("Unexpected refresh") },
      coordinatedRefresh: { _, _, _, _ in
        await beforeLocalRefresh()
        return .init(accepted: true, diagnosticCode: nil)
      },
      stageFile: focused.stageFile, unstageFile: focused.unstageFile, stageFiles: focused.stageFiles,
      unstageFiles: focused.unstageFiles, stageAll: focused.stageAll, unstageAll: focused.unstageAll,
      commit: focused.commit, traceRecorder: nil, recordActivity: nil)
    _ = await model.retargetAndResolve(.init(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Shell", sourcePaneIndex: 0, localCWD: checkout.root, cwdSource: .requested))
    focused.models["tab"] = model
    let context = try XCTUnwrap(model.state.resolvedContext)
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: checkout, repositoryID: repository, contextGeneration: context.contextGeneration)
    await repositoryStore.bind(binding)
    let query = try GitHubPullRequestListQuery(
      repositoryID: repository, selection: .initial, generation: binding.contextGeneration)
    let readToken = await repositoryStore.beginListRead(binding: binding, query: query)
    _ = await repositoryStore.acceptList([summary], for: try XCTUnwrap(readToken), source: .runtime)

    let client = ServerServiceClient(transport: server)
    let handshake = try await client.handshake()
    let owner = ServerGitHubService(
      client: try client.pinLocalOwner(handshake), handshake: handshake,
      binding: .init(identity: handshake.cursor.identity, repository: .init(root: checkout.root, token: "repo")),
      rebind: { _ in throw ServerServiceError.staleIdentity })
    let ownerWorkflow = GitHubOwnerMutationWorkflow(
      client: { _ in owner }, coordinator: operationCoordinator, reconcile: { _ in })
    let workflow = GitHubWorkflowCoordinator(
      repositoryStore: repositoryStore, focusedRepoStore: focused,
      operationCoordinator: operationCoordinator, restoration: Task {},
      activityEventStore: nil, traceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      ownerMutation: ownerWorkflow, executorReference: GitHubWorkflowExecutorReference(),
      browserHandoff: { fatalError("Unexpected browser handoff") })
    let executor = GitHubProductionReconciliationRunner()
    let production = GitHubProductionWorkflowCoordinator(
      executor: executor, gitRunner: GitProcessCommandRunner(), operationQueue: queue,
      operationCoordinator: operationCoordinator, runCleanup: { _ in fatalError("Owner cleanup") },
      focusedRepoStore: focused, ownerMutation: ownerWorkflow, workflowProvider: { workflow })
    let mergeAuthority = try GitHubPullRequestMergeAuthority(
      repositoryID: repository, pullRequestNumber: summary.id.number, baseRefName: summary.baseRefName,
      mode: .ordinary(allowedMethods: [.squash], defaultMethod: .squash))
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: binding, currentQuery: nil, pullRequest: summary, createCapability: nil,
      workspaceTabID: "tab", mergeAuthority: mergeAuthority)
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: "target", contextGeneration: binding.contextGeneration)
    let detail = GitHubPullRequestDetail(summary: summary, checks: checks)
    let service = GitHubPullRequestMutationService(
      executor: executor, coordinator: operationCoordinator, readPresentation: { _ in presentation },
      readDetail: { _ in detail }, readAuthority: { _ in mergeAuthority }, ownerMutation: ownerWorkflow)
    production.mergeSessions["form"] = .init(
      service: service, presentation: presentation, authority: mergeAuthority,
      cleanup: .init(
        localRepositoryID: checkout, bindingLocalHead: nil,
        pullRequestLocalHead: try GitHubLocalRefIdentity(
          fullRef: "refs/heads/feature", objectID: summary.headObjectID),
        pullRequestLocalHeadIsCurrent: false, switchTargets: [:],
        remoteHead: try GitHubHeadRefIdentity(
          repositoryID: repository, fullRef: "refs/heads/feature", objectID: summary.headObjectID)),
      summary: summary, sheetDetail: detail)
    production.modalCoordinator.mergeFormValues["form"] = .init(
      method: .squash, deleteLocalHead: localCleanup, deleteRemoteHead: !localCleanup,
      switchTarget: nil)
    return OwnerMergeFixture(
      store: repositoryStore, model: model, binding: binding, summary: summary,
      authority: authority, workflow: workflow, production: production)
  }

  func testGitHubMutationRefreshRetainsCapturedRemoteExecutionUntilCompletion() async throws {
    let remote = try remoteContext(host: "checkout.invalid", pane: "one")
    let store = GitRepositoryStore()
    let executions = executionRuntime(
      remote: remote, transport: ExecutionDiscoveryTransport(), store: store)
    let app = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), activityEventStore: InMemoryActivityEventSink(), copyToPasteboard: { _ in })
    var refreshCount = 0
    var captured: GitRepositoryServiceBundle?
    let model = selectionModel(
      runtime: executions, cacheLookup: { await store.model(for: $0) },
      coordinatedRefresh: { repository, effect, receipt, _ in
        guard effect.triggers.contains(.mutation) else {
          return .init(accepted: true, diagnosticCode: nil)
        }
        refreshCount += 1
        let request = GitCoalescedRefreshRequest(
          acquisition: .init(repositoryID: repository, generation: 1),
          requestedSlices: effect.repositorySlices, effect: effect,
          consumerReceipts: receipt.map { [.sidebar($0)] } ?? [], createdAt: Date(),
          ownershipLease: GitRefreshOwnershipLease())
        let bound = await executions.bundle(for: request)
        XCTAssertNotNil(bound)
        XCTAssertTrue(bound === captured)
        await Task.yield()
        XCTAssertTrue(executions.operationBundle(for: .init("checkout-refresh")) === captured)
        return .init(accepted: true, diagnosticCode: nil)
      })
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: executions))
    captured = try XCTUnwrap(model.executionBundle)
    app.gitFocusedRepoRuntimeStore.models["tab"] = model
    app.gitFocusedRepoRuntimeStore.executionRuntime = executions
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: try GitHubRepositoryBinding(
        localRepositoryID: captured!.repositoryID,
        repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
        contextGeneration: 1),
      currentQuery: nil, pullRequest: nil, createCapability: nil, workspaceTabID: "tab")
    await app.gitHubProductionWorkflowCoordinator.refreshLocal(
      authority, domains: [.branch, .status], operationID: "checkout-refresh",
      executionBundle: captured)
    XCTAssertEqual(refreshCount, 1)
    XCTAssertNil(executions.operationBundle(for: .init("checkout-refresh")))
    await model.selectRepository(GitRepositoryID(root: "/work/zeta", endpoint: remote.1.endpoint))
    await app.gitHubProductionWorkflowCoordinator.refreshLocal(
      authority, domains: [.branch], operationID: "checkout-refresh", executionBundle: captured)
    XCTAssertEqual(refreshCount, 1, "Do not refresh a different repository after retargeting")
  }

  func testGitHubMutationRefreshFinishesUnderRepeatedWatcherPressure() async throws {
    let remote = try remoteContext(host: "checkout.invalid", pane: "one")
    let repositoryStore = GitRepositoryStore()
    let executions = executionRuntime(
      remote: remote, transport: ExecutionDiscoveryTransport(), store: repositoryStore)
    let pressure = GitHubRefreshWatcherPressure()
    let coalescer = GitRefreshCoalescer(
      repositoryStore: repositoryStore, watcherDelay: .milliseconds(20), acquire: pressure.acquire)
    await pressure.attach(coalescer)
    let refresh: GitFocusedRepoCoordinatedRefresh = { repository, effect, _, _ in
      guard effect.triggers.contains(.mutation) else { return .init(accepted: true, diagnosticCode: nil) }
      await coalescer.submit(repositoryID: repository, effect: effect)
      await coalescer.drain(repositoryID: repository)
      return .init(accepted: true, diagnosticCode: nil)
    }
    let model = selectionModel(
      runtime: executions, cacheLookup: { await repositoryStore.model(for: $0) },
      coordinatedRefresh: refresh)
    defer { model.close() }
    _ = await model.retargetAndResolve(try target(remote.0, runtime: executions))
    let bundle = try XCTUnwrap(model.executionBundle)
    let app = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), activityEventStore: InMemoryActivityEventSink(), copyToPasteboard: { _ in })
    let original = app.gitFocusedRepoRuntimeStore
    let store = GitFocusedRepoRuntimeStore(
      resolver: original.resolver, cacheLookup: original.cacheLookup, refresher: original.refresher,
      stageFile: original.stageFile, unstageFile: original.unstageFile,
      stageFiles: original.stageFiles, unstageFiles: original.unstageFiles,
      stageAll: original.stageAll, unstageAll: original.unstageAll, commit: original.commit,
      traceRecorder: nil, coordinatedRefresh: refresh,
      beginCoordinatedMutation: { repository, operation in
        await coalescer.beginMutation(repositoryID: repository, operationID: operation)
      },
      endCoordinatedMutation: { repository, operation in
        await coalescer.endMutation(repositoryID: repository, operationID: operation)
      })
    store.models["tab"] = model
    store.executionRuntime = executions
    let originalCoordinator = app.gitHubProductionWorkflowCoordinator
    let coordinator = GitHubProductionWorkflowCoordinator(
      executor: originalCoordinator.executor, gitRunner: originalCoordinator.gitRunner,
      operationQueue: originalCoordinator.operationQueue,
      operationCoordinator: originalCoordinator.operationCoordinator,
      runCleanup: originalCoordinator.runCleanup, focusedRepoStore: store, runtimeProvider: { nil })
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: try GitHubRepositoryBinding(
        localRepositoryID: bundle.repositoryID,
        repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
        contextGeneration: 1),
      currentQuery: nil, pullRequest: nil, createCapability: nil, workspaceTabID: "tab")
    await coordinator.refreshLocal(
      authority, domains: [.branch, .status], operationID: "checkout-pressure",
      executionBundle: bundle)
    let completed = await pressure.count
    XCTAssertEqual(completed, 1, "Checkout must finish before trailing watcher refreshes")
    XCTAssertNil(executions.operationBundle(for: .init("checkout-pressure")))
    await pressure.stopInjecting()
    if completed == 1 { await pressure.waitForTrailing() }
    await coalescer.drain(repositoryID: bundle.repositoryID)
    let afterTrailing = await pressure.count
    XCTAssertGreaterThan(afterTrailing, completed, "Ending the mutation must release watcher work")
    await coalescer.removeAllDemand(repositoryID: bundle.repositoryID)
    await coalescer.drain(repositoryID: bundle.repositoryID)
  }
}

private actor GitHubRefreshWatcherPressure {
  var coalescer: GitRefreshCoalescer?
  private(set) var count = 0
  private var injectsWatchers = true
  private var trailing: CheckedContinuation<Void, Never>?

  func attach(_ coalescer: GitRefreshCoalescer) { self.coalescer = coalescer }
  func stopInjecting() { injectsWatchers = false }
  func waitForTrailing() async {
    if count >= 2 { return }
    await withCheckedContinuation { trailing = $0 }
  }

  func acquire(_ request: GitCoalescedRefreshRequest) async -> GitRepositoryRefreshOutcome? {
    count += 1
    if count >= 2 { trailing?.resume(); trailing = nil }
    if injectsWatchers, count <= 3 {
      for _ in 0..<5 {
        await coalescer?.submit(
          repositoryID: request.acquisition.repositoryID,
          effect: .init(repositorySlices: [.branch], triggers: [.watcher], requestCount: 1))
      }
    }
    return nil
  }
}

private actor GitHubRefreshGate {
  private(set) var calls = 0
  private(set) var scope: GitHubEnvironmentScope.Snapshot?
  private var continuation: CheckedContinuation<Void, Never>?
  private var released = false

  func pause() async {
    calls += 1
    scope = GitHubEnvironmentScope.current
    guard !released else { return }
    await withCheckedContinuation { continuation = $0 }
  }

  func release() {
    released = true
    continuation?.resume()
    continuation = nil
  }
}

private actor OwnerCloseCompletionStub: ServerServiceTransport {
  let watcher: Bool
  private var listCalls = 0
  private(set) var recoveryCalls = 0

  init(watcher: Bool) { self.watcher = watcher }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try XCTUnwrap(frame["service"] as? [String: Any])
    let method = try XCTUnwrap(service["method"] as? String)
    var operation: [String: Any] = [
      "operationID": "close", "kind": "close", "phase": "dispatch", "revision": 1,
      "running": watcher, "published": false, "cleanupCompleted": 0,
    ]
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
    case "github.mutation.listUnfinished":
      listCalls += 1
      result = ["operations": listCalls == 1 ? [operation] : []]
    case "github.mutation.recover":
      recoveryCalls += 1
      operation["phase"] = "terminal"
      operation["running"] = false
      operation["result"] = ["outcome": "applied", "pullRequestNumber": 12]
      result = operation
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
