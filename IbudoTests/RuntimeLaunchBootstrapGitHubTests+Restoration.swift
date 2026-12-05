import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapGitHubTests {
  func testInitialTargetLoadsOnOpenWithoutCachedBindingOrManualSync() async throws {
    let directory = try runtimeTemporaryDirectory()
    try GitHubHTTPTestPayload.prepareRepository(at: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionReconciliationRunner()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      },
      githubHTTPExecutor: runner)

    await runtime.reconcileGitFocusedRepoRuntime()
    let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(
      try resolvedContext(in: runtime))
    let ready = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(ready)
    let initialCommands = await runner.snapshot()
    XCTAssertTrue(initialCommands.isEmpty)
    let initialPanel = GitPanelModel(
      state: nativeWorkspaceTabGitPanelState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime),
      transient: nativeWorkspaceTabGitPanelTransientState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime))
    XCTAssertEqual(initialPanel.pullRequests?.statusMessage, "Loading pull requests…")
    let loadRequest = try XCTUnwrap(initialPanel.pullRequests?.loadOnOpenRequest)
    XCTAssertEqual(loadRequest, initialPanel.pullRequests?.filterRequest(.initial))
    let load = await runtime.gitHubWorkflowCoordinator.selectPullRequestList(
      targetID: targetID, filter: .initial, showsCurrentBranch: false)
    XCTAssertEqual(load, .succeeded)
    let loaded = await waitUntilGitContext {
      let panel = GitPanelModel(
        state: nativeWorkspaceTabGitPanelState(
          tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime),
        transient: nativeWorkspaceTabGitPanelTransientState(
          tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime))
      return panel.pullRequests?.listMessage == "No pull requests."
    }
    XCTAssertTrue(loaded)
    let panel = GitPanelModel(
      state: nativeWorkspaceTabGitPanelState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime),
      transient: nativeWorkspaceTabGitPanelTransientState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime))
    XCTAssertNil(panel.pullRequests?.statusMessage)
    XCTAssertFalse(panel.pullRequests?.isRefreshing == true)
    let commandKinds = await runner.snapshot()
    XCTAssertEqual(commandKinds, [.repository, .list])
  }

  func testGitHubSyncUsesTracedGitPanelAsyncDispatchAndRefreshes() async throws {
    let directory = try runtimeTemporaryDirectory()
    try GitHubHTTPTestPayload.prepareRepository(at: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionReconciliationRunner()
    let trace = GitHubTraceLineProbe()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      lineSink: trace.append,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      },
      githubHTTPExecutor: runner)
    await runtime.reconcileGitFocusedRepoRuntime()
    let projected = await waitUntilGitContext {
      nativeWorkspaceTabGitPanelTransientState(
        tabID: runtime.workspaceTabStore.selectedTabID,
        runtime: runtime
      ).pullRequestsProjection?.repositoryTargetID != nil
    }
    XCTAssertTrue(projected)
    let focusedContext = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    await runtime.gitHubRepositoryStore.bind(
      try GitHubRepositoryBinding(
        localRepositoryID: focusedContext.repositoryID,
        repositoryID: repositoryID,
        contextGeneration: focusedContext.contextGeneration))
    let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(focusedContext)
    let targetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)
    let panel = GitPanelModel(
      state: nativeWorkspaceTabGitPanelState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime),
      transient: nativeWorkspaceTabGitPanelTransientState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime))
    let request = try XCTUnwrap(panel.pullRequests?.syncRequest)
    let completion = GitHubPanelDispatchCompletionProbe()
    var refreshCount = 0

    let immediate = dispatchGitPanelActionIfAsync(
      request,
      context: runtime.currentActionContextSnapshot(),
      runtime: runtime,
      tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtime.runtimeTraceRecorder),
      refresh: { refreshCount += 1 },
      completion: { completion.record($0) })

    guard case .succeeded = immediate else {
      return XCTFail("Expected immediate GitHub async receipt: \(String(describing: immediate))")
    }
    let completed = try await completion.wait()
    let commandKinds = await runner.snapshot()
    XCTAssertEqual(completed, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    XCTAssertEqual(refreshCount, 1)
    XCTAssertEqual(
      commandKinds,
      [.repository, .list])
    XCTAssertTrue(trace.text.contains("\"action.id\":\"github.refresh_pull_requests\""))
    XCTAssertTrue(trace.text.contains("\"action.source\":\"git_panel\""))
    XCTAssertTrue(trace.text.contains("\"action.result\":\"succeeded\""))
  }

  func testFailedFirstGitHubListProjectsFailureInsteadOfRetainingLoading() async throws {
    let directory = try runtimeTemporaryDirectory()
    try GitHubHTTPTestPayload.prepareRepository(at: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionReconciliationRunner(failingKind: .list)
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      },
      githubHTTPExecutor: runner)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(context)
    let ready = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(ready)
    _ = await runtime.gitHubWorkflowCoordinator.refresh(targetID: targetID)
    let failed = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.repository?.lists[.initial]?.refreshState
        == .failedRetainingData
    }
    XCTAssertTrue(failed)
    let repository = await runtime.gitHubRepositoryStore.model(for: context.repositoryID)
    XCTAssertEqual(repository?.metadata.refreshState, .accepted)
    XCTAssertEqual(repository?.current.refreshState, .idle)
    XCTAssertEqual(
      repository?.lists[GitHubPullRequestListSelection(filter: .open)]?.refreshState,
      .failedRetainingData)

    let failedPanel = GitPanelModel(
      state: nativeWorkspaceTabGitPanelState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime),
      transient: nativeWorkspaceTabGitPanelTransientState(
        tabID: runtime.workspaceTabStore.selectedTabID, runtime: runtime))
    XCTAssertNil(failedPanel.pullRequests?.statusMessage)
    XCTAssertEqual(
      failedPanel.pullRequests?.currentMessage,
      "Select a remote to check the current branch for a pull request.")
    XCTAssertEqual(
      failedPanel.pullRequests?.listMessage,
      "Pull request refresh failed.")
  }

  func testGitHubConfirmationRemainsOwnedByModalDispatch() async throws {
    let directory = try runtimeTemporaryDirectory()
    try GitHubHTTPTestPayload.prepareRepository(at: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let hooks = GitHubWorkflowHookProbe()
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      }, githubWorkflowExecutorFactory: { _, _ in hooks })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: summary)
    let targetID = try projectedPullRequestTargetID(
      summary, runtime: runtime, tabID: context.workspaceTabID)
    let request = ActionRequest(
      id: "github.close_pull_request",
      payload: ["target_id": .string(targetID)])
    let actionContext = Self.actionContext(prepared.context)
    let completion = GitHubPanelDispatchCompletionProbe()
    var requestedGitConfirmation = false

    let immediate = dispatchGitPanelActionIfAsync(
      request,
      context: actionContext,
      runtime: runtime,
      tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtime.runtimeTraceRecorder),
      confirmAction: { _ in
        requestedGitConfirmation = true
        return false
      },
      completion: { completion.record($0) })

    guard case .succeeded = immediate else {
      return XCTFail("Expected immediate GitHub async receipt: \(String(describing: immediate))")
    }
    guard case .requiresConfirmation(let prompt) = try await completion.wait() else {
      return XCTFail("Expected GitHub modal confirmation ownership")
    }
    XCTAssertFalse(requestedGitConfirmation)
    let confirmed = try await runtime.actionDispatcher.dispatchAsync(
      request, context: actionContext, confirmation: .confirmed(prompt.id))
    XCTAssertEqual(confirmed, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    XCTAssertEqual(hooks.actionIDs, ["github.close_pull_request"])
  }

  func testMutationAvailabilityWaitsForCapturedAuthorityRestoration() async throws {
    let directory = try runtimeTemporaryDirectory()
    try GitHubHTTPTestPayload.prepareRepository(at: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: context.repositoryID, repositoryID: repositoryID,
      contextGeneration: context.contextGeneration)
    let query = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: "refs/heads/main",
      localHeadObjectID: GitObjectID(String(repeating: "b", count: 40)),
      head: GitHubHeadRefIdentity(
        repositoryID: repositoryID, fullRef: "refs/heads/main",
        objectID: GitObjectID(String(repeating: "a", count: 40))),
      generation: context.contextGeneration)
    let current = GitHubPersistedCurrentQuery(
      query: query,
      upstream: try GitHubPublishedUpstream(
        remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/main",
        headFullRef: "refs/heads/main",
        remoteTrackingObjectID: GitObjectID(String(repeating: "a", count: 40))))
    let gate = GitHubTargetRestorationGate()
    let network = GitHubRestorationReadProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in
        await gate.wait()
        return repositoryID
      },
      saveBinding: { _, _ in }, loadCurrentQuery: { _ in current },
      saveCurrentQuery: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in
          await network.record()
          throw GitHubRestorationTestError.unexpectedRead
        },
        current: { _ in
          await network.record()
          throw GitHubRestorationTestError.unexpectedRead
        },
        list: { _ in
          await network.record()
          throw GitHubRestorationTestError.unexpectedRead
        }),
      persistence: persistence)
    await store.bind(binding)
    try await acceptRuntimeAuthority(
      store: store, binding: binding, query: query, repositoryID: repositoryID)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        await network.record()
        throw GitHubRestorationTestError.unexpectedRead
      },
      resolvePublishedHead: { _, _ in
        await network.record()
        throw GitHubRestorationTestError.unexpectedRead
      },
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let operationStateRestored = await coordinator.waitUntilRestored()
    XCTAssertTrue(operationStateRestored)
    let targetID = coordinator.captureLocalContext(attached)
    try await gate.waitUntilEntries(1)
    for _ in 0..<5 {
      XCTAssertEqual(coordinator.captureLocalContext(attached), targetID)
    }
    for _ in 0..<20 { await Task.yield() }
    let request = ActionRequest(
      id: "github.create_pull_request",
      payload: ["target_id": .string(targetID), "form_id": .string("form")])
    let syncRequest = ActionRequest(
      id: "github.refresh_pull_requests",
      payload: ["target_id": .string(targetID)])
    let actionContext = Self.actionContext(attached)
    let handlers = GitHubActionHandlers(
      availability: { request, context in
        MainActor.assumeIsolated {
          coordinator.availability(request, context: context)
        }
      },
      refreshPullRequests: { targetID, _ in
        await coordinator.refresh(targetID: targetID)
      })
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let syncDescriptor = try XCTUnwrap(
      registry.descriptor(for: "github.refresh_pull_requests"))

    XCTAssertNotEqual(coordinator.availability(request, context: actionContext), .available)
    XCTAssertNotEqual(coordinator.availability(syncRequest, context: actionContext), .available)
    let blockedDispatch = try await syncDescriptor.asyncHandler?(
      syncRequest, actionContext, .none, { $0() })
    XCTAssertEqual(
      blockedDispatch,
      .unavailable(
        ActionUnavailable(
          reason: "The captured GitHub authority is stale.",
          diagnosticCode: "stale_github_authority")))
    let blockedReadCount = await network.readCount()
    XCTAssertEqual(blockedReadCount, 0)
    let publishedAvailability = GitHubPublishedAvailabilityProbe()
    let readinessPublication = expectation(
      description: "GitHub target readiness published to the panel")
    withObservationTracking {
      _ =
        runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.repositoryTargetID
    } onChange: {
      MainActor.assumeIsolated {
        publishedAvailability.record(
          coordinator.availability(syncRequest, context: actionContext))
        readinessPublication.fulfill()
      }
    }
    let readiness = Task { await coordinator.waitUntilTargetReady(targetID) }
    await gate.releaseNext()
    await fulfillment(of: [readinessPublication], timeout: 1)
    let targetReady = await readiness.value
    XCTAssertTrue(targetReady)
    XCTAssertEqual(publishedAvailability.value, .available)
    let restoredProjection = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?.gitHubProjection)
    XCTAssertEqual(restoredProjection.repositoryTargetID, targetID)
    XCTAssertEqual(coordinator.availability(syncRequest, context: actionContext), .available)
    try await acceptRuntimeAuthority(
      store: store, binding: binding, query: query, repositoryID: repositoryID)
    await coordinator.reproject(targetID: targetID)
    XCTAssertEqual(coordinator.availability(request, context: actionContext), .available)
    XCTAssertEqual(coordinator.availability(syncRequest, context: actionContext), .available)
    for _ in 0..<5 {
      XCTAssertEqual(coordinator.captureLocalContext(attached), targetID)
    }
    XCTAssertEqual(coordinator.availability(syncRequest, context: actionContext), .available)
    let repositoryResolutionReadCount = await network.readCount()
    XCTAssertEqual(repositoryResolutionReadCount, 0)
  }

  func testReplacedTargetCannotBeMarkedReadyByOlderRestoration() async throws {
    let directory = try runtimeTemporaryDirectory()
    try GitHubHTTPTestPayload.prepareRepository(at: directory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let first = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration)
    let second = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration + 1)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let gate = GitHubTargetRestorationGate()
    let network = GitHubRestorationReadProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in
        await gate.wait()
        return repositoryID
      },
      saveBinding: { _, _ in })
    let store = GitHubRepositoryStore(persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        await network.record()
        throw GitHubRestorationTestError.unexpectedRead
      },
      resolvePublishedHead: { _, _ in
        await network.record()
        throw GitHubRestorationTestError.unexpectedRead
      },
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let operationStateRestored = await coordinator.waitUntilRestored()
    XCTAssertTrue(operationStateRestored)
    let firstTargetID = coordinator.captureLocalContext(first)
    try await gate.waitUntilEntries(1)
    let secondTargetID = coordinator.captureLocalContext(second)
    try await gate.waitUntilEntries(2)
    XCTAssertNotEqual(firstTargetID, secondTargetID)
    let syncRequest = ActionRequest(
      id: "github.refresh_pull_requests",
      payload: ["target_id": .string(secondTargetID)])
    let actionContext = Self.actionContext(second)

    await gate.releaseNext()
    let oldTargetReady = await coordinator.waitUntilTargetReady(firstTargetID)
    XCTAssertFalse(oldTargetReady)
    XCTAssertNotEqual(coordinator.availability(syncRequest, context: actionContext), .available)
    let blockedReadCount = await network.readCount()
    XCTAssertEqual(blockedReadCount, 0)

    await gate.releaseNext()
    let secondTargetReady = await coordinator.waitUntilTargetReady(secondTargetID)
    XCTAssertTrue(secondTargetReady)
    XCTAssertEqual(coordinator.availability(syncRequest, context: actionContext), .available)
  }

  private func acceptRuntimeAuthority(
    store: GitHubRepositoryStore, binding: GitHubRepositoryBinding,
    query: GitHubCurrentBranchQueryIdentity, repositoryID: GitHubRepositoryID
  ) async throws {
    let capturedMetadataToken = await store.beginMetadataRead(binding: binding)
    let metadataToken = try XCTUnwrap(capturedMetadataToken)
    _ = await store.acceptMetadata(
      try GitHubRepositoryMetadata(
        repositoryID: repositoryID,
        url: URL(string: "https://github.com/owner/repository")!,
        defaultBranch: "main"),
      for: metadataToken, source: .runtime)
    let capturedCurrentToken = await store.beginCurrentRead(binding: binding, query: query)
    let currentToken = try XCTUnwrap(capturedCurrentToken)
    _ = await store.acceptCurrent(nil, for: currentToken, source: .runtime)
  }
}

private final class GitHubPublishedAvailabilityProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var availability: ActionAvailability?

  var value: ActionAvailability? {
    lock.withLock { availability }
  }

  func record(_ availability: ActionAvailability) {
    lock.withLock { self.availability = availability }
  }
}

@MainActor
private final class GitHubPanelDispatchCompletionProbe {
  private var result: ActionDispatchResult?
  private var recorded = false

  func record(_ result: ActionDispatchResult?) {
    self.result = result
    recorded = true
  }

  func wait(file: StaticString = #filePath, line: UInt = #line) async throws
    -> ActionDispatchResult?
  {
    try await waitForGitTest("panel dispatch completion", file: file, line: line) { recorded }
    return result
  }
}

private actor GitHubTargetRestorationGate {
  private var continuations: [CheckedContinuation<Void, Never>] = []
  private var entryCount = 0

  func wait() async {
    entryCount += 1
    await withCheckedContinuation { continuations.append($0) }
  }

  func waitUntilEntries(
    _ expectedCount: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("restoration gate entries", file: file, line: line) {
      entryCount >= expectedCount
    }
  }

  func releaseNext() {
    guard !continuations.isEmpty else { return }
    continuations.removeFirst().resume()
  }
}

private enum GitHubRestorationTestError: Error { case unexpectedRead }

private actor GitHubRestorationReadProbe {
  private var count = 0

  func record() { count += 1 }
  func readCount() -> Int { count }
}
