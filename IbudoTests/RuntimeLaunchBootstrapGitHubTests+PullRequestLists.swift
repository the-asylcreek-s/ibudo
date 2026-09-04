import Foundation
import IbudoBrowserRuntime
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapGitHubTests {
  func testAppliedMutationRefreshForcesCurrentAndSelectedListReadback() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: context.repositoryID, repositoryID: repositoryID,
      contextGeneration: context.contextGeneration)
    let localObjectID = try GitObjectID(String(repeating: "b", count: 40))
    let remoteObjectID = try GitObjectID(String(repeating: "a", count: 40))
    let query = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: "refs/heads/feature",
      localHeadObjectID: localObjectID,
      head: GitHubHeadRefIdentity(
        repositoryID: repositoryID, fullRef: "refs/heads/feature",
        objectID: remoteObjectID),
      generation: context.contextGeneration)
    let summary = try Self.pullRequest(
      repositoryID: repositoryID, headObjectID: remoteObjectID)
    let currentProbe = GitHubCurrentQueryProbe()
    await currentProbe.setResult(summary)
    let listProbe = GitHubListQueryProbe(result: [summary])
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in GitHubCachedProjection(value: nil, freshness: .fresh) },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [], freshness: .fresh) },
      saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in throw GitHubRuntimeTestError.unexpectedRead },
        current: { query in await currentProbe.read(query) },
        list: { query in await listProbe.read(query) }),
      persistence: persistence)
    await store.bind(binding)
    let capturedCurrentToken = await store.beginCurrentRead(binding: binding, query: query)
    let currentToken = try XCTUnwrap(capturedCurrentToken)
    let currentAccepted = await store.acceptCurrent(
      nil, for: currentToken, source: .runtime)
    XCTAssertTrue(currentAccepted)
    let listQuery = try GitHubPullRequestListQuery(
      repositoryID: repositoryID, selection: .initial,
      generation: context.contextGeneration)
    let capturedListToken = await store.beginListRead(binding: binding, query: listQuery)
    let listToken = try XCTUnwrap(capturedListToken)
    let listAccepted = await store.acceptList([], for: listToken, source: .runtime)
    XCTAssertTrue(listAccepted)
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
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: binding, currentQuery: query, pullRequest: nil,
      createCapability: nil)

    await coordinator.refreshMutationProjections(authority)

    let currentReadCount = await currentProbe.readCount()
    let listReadCount = await listProbe.readCount()
    let refreshed = await store.model(for: context.repositoryID)
    XCTAssertEqual(currentReadCount, 1)
    XCTAssertEqual(listReadCount, 1)
    XCTAssertEqual(refreshed?.current.value, summary)
    XCTAssertEqual(
      refreshed?.lists[.initial]?.value,
      [summary])
  }

  func testAppliedCreateRebindsAuthorityAfterPublishedHeadMoves() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let oldContext = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration,
      localObjectID: String(repeating: "b", count: 40),
      remoteObjectID: String(repeating: "a", count: 40))
    let branchName = try XCTUnwrap(oldContext.snapshot?.branch.currentName)
    let localFullRef = "refs/heads/\(branchName)"
    let remoteTrackingFullRef = "refs/remotes/team/\(branchName)"
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let oldHead = try GitObjectID(String(repeating: "a", count: 40))
    let localHead = try GitObjectID(String(repeating: "b", count: 40))
    let oldQuery = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: localFullRef,
      localHeadObjectID: localHead,
      head: GitHubHeadRefIdentity(
        repositoryID: repositoryID, fullRef: localFullRef, objectID: oldHead),
      generation: context.contextGeneration)
    let oldUpstream = try GitHubPublishedUpstream(
      remoteName: "team", remoteTrackingFullRef: remoteTrackingFullRef,
      headFullRef: localFullRef, remoteTrackingObjectID: oldHead)
    let summary = try Self.pullRequest(
      repositoryID: repositoryID, headObjectID: localHead)
    let currentProbe = GitHubCurrentQueryProbe()
    await currentProbe.setResult(summary)
    let listProbe = GitHubListQueryProbe(result: [summary])
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: repositoryID,
      url: URL(string: "https://github.com/owner/repository")!,
      defaultBranch: "main")
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in GitHubCachedProjection(value: metadata, freshness: .fresh) },
      saveRepository: { _, _ in },
      loadCurrent: { _, _ in GitHubCachedProjection(value: nil, freshness: .fresh) },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [], freshness: .fresh) },
      saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in repositoryID }, saveBinding: { _, _ in },
      loadCurrentQuery: { _ in
        GitHubPersistedCurrentQuery(query: oldQuery, upstream: oldUpstream)
      }, saveCurrentQuery: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in metadata },
        current: { query in await currentProbe.read(query) },
        list: { query in await listProbe.read(query) }),
      persistence: persistence)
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
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let oldTargetID = coordinator.captureLocalContext(oldContext)
    let oldTargetReady = await coordinator.waitUntilTargetReady(oldTargetID)
    XCTAssertTrue(oldTargetReady)
    let oldSelection = try GitHubPullRequestListSelection(
      filter: .open,
      currentBranch: GitHubPullRequestCurrentBranchScope(
        localFullRef: localFullRef, localHeadObjectID: localHead,
        headFullRef: localFullRef, headObjectID: oldHead))
    let selected = await store.selectList(
      oldSelection, for: context.repositoryID)
    XCTAssertTrue(selected)
    let pushedContext = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration,
      localObjectID: String(repeating: "b", count: 40),
      remoteObjectID: String(repeating: "b", count: 40))
    let pushedTargetID = coordinator.captureLocalContext(pushedContext)
    let pushedTargetReady = await coordinator.waitUntilTargetReady(pushedTargetID)
    XCTAssertTrue(pushedTargetReady)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: try GitHubRepositoryBinding(
        localRepositoryID: context.repositoryID, repositoryID: repositoryID,
        contextGeneration: context.contextGeneration),
      currentQuery: oldQuery, pullRequest: nil,
      createCapability: .confirmedNoCurrent(
        oldQuery, selectedRemote: nil, liveHead: nil),
      workspaceTabID: context.workspaceTabID,
      localFullRef: localFullRef, localHeadObjectID: localHead,
      publishedUpstream: oldUpstream)

    await coordinator.refreshMutationProjections(
      authority,
      appliedCreateHead: try GitHubHeadRefIdentity(
        repositoryID: repositoryID, fullRef: localFullRef,
        objectID: oldHead))

    let capturedQuery = await currentProbe.query()
    let capturedListQuery = await listProbe.query()
    let refreshed = await store.model(for: context.repositoryID)
    XCTAssertEqual(capturedQuery?.head.objectID, localHead)
    XCTAssertEqual(capturedListQuery?.selection.currentBranch?.headObjectID, localHead)
    XCTAssertEqual(refreshed?.selectedList.currentBranch?.headObjectID, localHead)
    XCTAssertEqual(refreshed?.current.value, summary)
  }

  func testCurrentPullRequestStillExposesCreateAction() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: summary)
    let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(
      prepared.context)
    let targetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(
      targetID)
    XCTAssertTrue(targetReady)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: targetID)
    let focused = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID))
    let projection = nativeGitHubPullRequestsProjection(focused)
    let model = GitPanelPullRequestModel(projection: projection, isAttached: true)

    XCTAssertTrue(projection.createEligible)
    let createRequest = try XCTUnwrap(model.createRequest)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        createRequest, context: Self.actionContext(prepared.context)),
      .available)
  }

  func testConfirmedNoCurrentExposesCreateAction() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID,
      current: nil)
    let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(
      prepared.context)
    let targetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(
      targetID)
    XCTAssertTrue(targetReady)
    await runtime.gitHubWorkflowCoordinator.reproject(targetID: targetID)
    let focused = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID))
    let projection = nativeGitHubPullRequestsProjection(focused)
    let model = GitPanelPullRequestModel(projection: projection, isAttached: true)

    XCTAssertTrue(projection.createEligible)
    XCTAssertNotNil(model.createRequest)
  }

  func testSyncCapturesCreateRemotesForUnpublishedBranch() async throws {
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
      generation: context.contextGeneration, remoteObjectID: nil,
      upstreamRemoteName: nil)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let remote = GitHubCreateRemoteObservation(
      remoteName: "origin", repositoryID: repositoryID,
      remoteTrackingFullRef: "refs/remotes/origin/main", objectID: nil)
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main")
        },
        current: { _ in throw GitHubRuntimeTestError.unexpectedRead },
        list: { _ in [] }),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let executor = GitHubWorkflowHookProbe()
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        try GitHubResolvedRepository(
          id: repositoryID,
          url: URL(string: "https://github.com/owner/repository")!,
          defaultBranch: "main", allowedMergeMethods: [.mergeCommit],
          defaultMergeMethod: .mergeCommit)
      },
      observeCreateHead: { selection in
        try GitHubCreateHeadObservation(
          repositoryID: repositoryID, fullRef: selection.headFullRef,
          objectID: nil, ownerKind: .user, ownerLogin: "owner")
      },
      resolveCreateRemotes: { _, _, _ in ["origin": remote] },
      executorReference: try boundGitHubExecutorReference(executor),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let targetID = coordinator.captureLocalContext(attached)
    let targetReady = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)
    let refreshed = await coordinator.refresh(targetID: targetID)
    XCTAssertEqual(refreshed, .succeeded)

    XCTAssertEqual(
      coordinator.openCreatePullRequest(
        targetID: targetID, context: Self.actionContext(attached)),
      .succeeded)
    XCTAssertEqual(
      executor.authorities.last.map { Array($0.createPresentationOptions.keys).sorted() } ?? [],
      ["origin"])
  }

  func testRefreshUpdatesCurrentAuthoritySelectedListAndOpenChecks() async throws {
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
    let currentProbe = GitHubCurrentQueryProbe()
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
        current: { query in await currentProbe.read(query) },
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
      resolvePublishedHead: { _, upstream in
        try GitHubHeadRefIdentity(
          repositoryID: repositoryID, fullRef: upstream.headFullRef,
          objectID: upstream.remoteTrackingObjectID)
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
    let targetReady = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)
    let restoredCurrentReadCount = await currentProbe.readCount()
    XCTAssertEqual(restoredCurrentReadCount, 0)

    let refresh = Task { @MainActor in await coordinator.refresh(targetID: targetID) }
    await probe.waitUntilStarted()
    let refreshedCurrentReadCount = await currentProbe.readCount()
    XCTAssertEqual(refreshedCurrentReadCount, 1)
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
    XCTAssertEqual(model?.current.source, .runtime)
    XCTAssertEqual(model?.lists[.initial]?.value, [summary, merged])
    let checkedIDs = await checkProbe.snapshot()
    XCTAssertEqual(checkedIDs, [summary.id])
    XCTAssertEqual(model?.checks[summary.id]?.value?.overallStatus, .passing)
    XCTAssertNil(model?.checks[merged.id])
  }
}
