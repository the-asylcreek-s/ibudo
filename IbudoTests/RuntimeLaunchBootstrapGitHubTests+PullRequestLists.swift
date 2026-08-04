import Foundation
import IbudoBrowserRuntime
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapGitHubTests {
  func testRefreshUsesOnlyTheSelectedListAndChecksOpenRows() async throws {
    let directory = try runtimeTemporaryDirectory()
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
      generation: context.contextGeneration,
      localObjectID: String(repeating: "b", count: 40),
      remoteObjectID: String(repeating: "a", count: 40))
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let merged = try Self.pullRequest(repositoryID: repositoryID, number: 13, state: .merged)
    let probe = GitHubListQueryProbe(result: [summary, merged], suspends: true)
    let checkProbe = GitHubCheckReadProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [], freshness: .fresh) },
      saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in repositoryID }, saveBinding: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main")
        },
        current: { _ in throw GitHubRuntimeTestError.unexpectedRead },
        list: { query in await probe.read(query) },
        checks: { id in try await checkProbe.read(id) }),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let restoration = Task { try await operations.restoreUnresolved() }
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations, restoration: restoration,
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in throw GitHubRuntimeTestError.unexpectedRead },
      resolvePublishedHead: { _, _ in throw GitHubRuntimeTestError.unexpectedRead },
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let operationStateRestored = await coordinator.waitUntilRestored()
    XCTAssertTrue(operationStateRestored)
    let targetID = coordinator.captureLocalContext(attached)
    let targetReady = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)

    let refresh = Task { @MainActor in await coordinator.refresh(targetID: targetID) }
    await probe.waitUntilStarted()
    let pending = await store.model(for: context.repositoryID)
    XCTAssertEqual(pending?.lists[.initial]?.refreshState, .pending)
    let coalescedRefresh = await coordinator.refresh(targetID: targetID)
    let readCount = await probe.readCount()
    XCTAssertEqual(coalescedRefresh, .succeeded)
    XCTAssertEqual(readCount, 1)
    await probe.release()
    let refreshResult = await refresh.value
    XCTAssertEqual(refreshResult, .succeeded)
    let reboundRepositoryID = await store.model(
      for: context.repositoryID)?.binding.repositoryID
    XCTAssertEqual(reboundRepositoryID, repositoryID)
    let capturedQuery = await probe.query()
    let query = try XCTUnwrap(capturedQuery)
    XCTAssertEqual(query.repositoryID, repositoryID)
    XCTAssertEqual(query.selection, .initial)
    XCTAssertEqual(query.generation, context.contextGeneration)
    let model = await store.model(for: context.repositoryID)
    XCTAssertEqual(model?.lists[.initial]?.value, [summary, merged])
    let checkedIDs = await checkProbe.snapshot()
    XCTAssertEqual(checkedIDs, [summary.id])
    XCTAssertEqual(model?.checks[summary.id]?.value?.overallStatus, .passing)
    XCTAssertNil(model?.checks[merged.id])
  }
}
