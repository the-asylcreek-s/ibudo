import Foundation
import IbudoCommands
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoCore

extension GitRepositoryExecutionRuntimeTests {
  func testGitHubMutationRefreshRetainsCapturedRemoteExecutionUntilCompletion() async throws {
    let remote = try remoteContext(host: "checkout.invalid", pane: "one")
    let store = GitRepositoryStore()
    let executions = executionRuntime(
      remote: remote, transport: ExecutionDiscoveryTransport(), store: store)
    let app = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in })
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
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), copyToPasteboard: { _ in })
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
