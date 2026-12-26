import Foundation
import IbudoBrowserRuntime
import IbudoCommands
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
        localFullRef: localFullRef, remoteName: "team", headFullRef: localFullRef))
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
    XCTAssertEqual(capturedListQuery?.selection, oldSelection)
    XCTAssertEqual(refreshed?.selectedList, oldSelection)
    XCTAssertEqual(refreshed?.current.value, summary)
  }

  func testCreateActionIsExposedWithOrWithoutCurrentPullRequest() async throws {
    for hasCurrent in [true, false] {
      let label = hasCurrent ? "current pull request" : "confirmed no current pull request"
      let directory = try runtimeTemporaryDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let runtime = try makeRuntime(
        localBinding: try await Self.verifiedGitHubCacheOwner(),
        defaultTerminalCWD: directory.path,
        gitFocusedRepoResolver: { path, _ in
          .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
        })
      await runtime.reconcileGitFocusedRepoRuntime()
      let context = try resolvedContext(in: runtime)
      let repositoryID = try GitHubRepositoryID(
        host: "github.com", nameWithOwner: "owner/repository")
      let summary = hasCurrent ? try Self.pullRequest(repositoryID: repositoryID) : nil
      let prepared = try await prepareAuthority(
        runtime: runtime, context: context, repositoryID: repositoryID,
        current: summary)
      let targetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(
        prepared.context)
      let targetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(
        targetID)
      XCTAssertTrue(targetReady, label)
      await runtime.gitHubWorkflowCoordinator.reproject(targetID: targetID)
      let focused = try XCTUnwrap(
        runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID))
      let projection = nativeGitHubPullRequestsProjection(focused)
      let model = GitPanelPullRequestModel(projection: projection, isAttached: true)

      XCTAssertTrue(projection.createEligible, label)
      if hasCurrent {
        let createRequest = try XCTUnwrap(model.createRequest, label)
        XCTAssertEqual(
          runtime.gitHubWorkflowCoordinator.availability(
            createRequest, context: Self.actionContext(prepared.context)),
          .available,
          label)
      } else {
        XCTAssertNotNil(model.createRequest, label)
      }
    }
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
      resolveRepository: { _ in
        try GitHubResolvedRepository(
          id: repositoryID, url: URL(string: "https://github.com/owner/repository")!,
          defaultBranch: "main", allowedMergeMethods: [.mergeCommit],
          defaultMergeMethod: .mergeCommit)
      },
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

    await currentProbe.holdNextRead()
    let refresh = Task { @MainActor in await coordinator.refresh(targetID: targetID) }
    try await currentProbe.waitForHeldRead()
    let backgroundRefreshed = await coordinator.refreshCapturedCurrentPullRequest(targetID: targetID)
    XCTAssertFalse(backgroundRefreshed)
    await currentProbe.releaseHeldRead()
    // Awaiting the list would hang if the background read superseded the manual read.
    if backgroundRefreshed {
      let result = await refresh.value
      return XCTFail("Background refresh superseded manual Sync: \(result)")
    }
    try await probe.waitUntilStarted()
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
    XCTAssertEqual(model?.lists[.initial]?.value, [merged, summary])
    let checkedIDs = await checkProbe.snapshot()
    XCTAssertEqual(checkedIDs, [summary.id])
    XCTAssertEqual(model?.checks[summary.id]?.value?.overallStatus, .passing)
    XCTAssertNil(model?.checks[merged.id])

    // The open count comes from the held Open list, whichever list is shown.
    _ = await store.selectList(.init(filter: .closed), for: context.repositoryID)
    for filter in [GitHubPullRequestFilter.closed, .open] {
      _ = await store.selectList(.init(filter: filter), for: context.repositoryID)
      await coordinator.reproject(targetID: targetID)
      let panel = nativeGitHubPullRequestsProjection(
        try XCTUnwrap(
          runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)))
      XCTAssertEqual(panel.selectedFilter, filter)
      XCTAssertEqual(panel.openCount, 1)
      XCTAssertEqual(Array(panel.mergeBlockers.keys), filter == .open ? [summary.id] : [])
    }
  }

  func testMergeSheetRefreshesAListOlderThanGitHub() async throws {
    try await openMergeSheetOnAListOlderThanGitHub(holdingListReads: false)
  }

  /// A pull request GitHub reports as changed reaches the sheet at once; the full list
  /// refreshes behind it.
  func testMergeSheetOpensWithoutWaitingForTheListRefresh() async throws {
    try await openMergeSheetOnAListOlderThanGitHub(holdingListReads: true)
  }

  private func openMergeSheetOnAListOlderThanGitHub(holdingListReads: Bool) async throws {
    let transport = GitOwnerFixture(
      identity: .init(serverID: "fixture", epoch: "epoch"), file: "file")
    let server = ServerGitService(client: ServerServiceClient(transport: transport))
    let serverBindings = try await server.discover(path: "/repo")
    let backend = GitHubRemoteBackend(server: server, binding: try XCTUnwrap(serverBindings.first))
    let runtime = try makeRuntime(
      defaultTerminalCWD: "/repo",
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let approved = try Self.pullRequest(repositoryID: repositoryID)
    // The list was read before the approval landed on GitHub.
    let stale = try GitHubPullRequestSummary(
      id: approved.id, title: approved.title, state: .open, isDraft: false,
      baseRefName: approved.baseRefName, headRefName: approved.headRefName,
      headObjectID: approved.headObjectID, headRepositoryID: approved.headRepositoryID,
      crossRepository: approved.crossRepository, mergeability: .mergeable,
      reviewDecision: .reviewRequired, url: approved.url, updatedAt: approved.updatedAt)
    let list = GitHubMergeListBox(stale)
    let authorityBaseRefs = GitHubMergeAuthorityBaseRefs()
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in repositoryID }, saveBinding: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main")
        }, current: { _ in nil },
        list: { _ in
          let summary = await list.read()
          let response = await GitHubRoutingHTTPExecutor().execute(
            GitHubHTTPRequest(host: repositoryID.host, path: "repos/owner/repository"))
          await list.record(response.statusCode)
          return [summary]
        }),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let executor = GitHubMergePresentationCapture()
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      backendProvider: { _ in backend },
      resolveRepository: { _ in
        try GitHubResolvedRepository(
          id: repositoryID, url: URL(string: "https://github.com/owner/repository")!,
          defaultBranch: "main", allowedMergeMethods: [.mergeCommit],
          defaultMergeMethod: .mergeCommit)
      },
      resolvePublishedHead: { _, upstream in
        try GitHubHeadRefIdentity(
          repositoryID: repositoryID, fullRef: upstream.headFullRef,
          objectID: upstream.remoteTrackingObjectID)
      },
      resolveMergeAuthority: { _, number, baseRef in
        await authorityBaseRefs.record(baseRef)
        return try GitHubPullRequestMergeAuthority(
          repositoryID: repositoryID, pullRequestNumber: number, baseRefName: "main",
          mode: .ordinary(allowedMethods: [.mergeCommit], defaultMethod: .mergeCommit))
      },
      readPullRequest: { _ in approved },
      executorReference: try boundGitHubExecutorReference(executor),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let repositoryTargetID = coordinator.captureLocalContext(
      Self.gitContext(
        localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
        generation: context.contextGeneration))
    let ready = await coordinator.waitUntilTargetReady(repositoryTargetID)
    XCTAssertTrue(ready)
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: context.repositoryID, repositoryID: repositoryID,
      contextGeneration: context.contextGeneration)
    await store.bind(binding)
    let capturedToken = await store.beginListRead(
      binding: binding,
      query: try GitHubPullRequestListQuery(
        repositoryID: repositoryID, selection: .initial,
        generation: context.contextGeneration))
    let accepted = await store.acceptList(
      [stale], for: try XCTUnwrap(capturedToken), source: .runtime)
    XCTAssertTrue(accepted)
    await coordinator.reproject(targetID: repositoryTargetID)
    let targetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.pullRequestTargetIDs[stale.id])
    await list.set(approved)
    if holdingListReads { await list.hold() }
    let readsBefore = await list.reads

    let opened = await coordinator.openMergePullRequest(targetID: targetID)
    XCTAssertEqual(opened, .succeeded)
    let invocation = try XCTUnwrap(executor.invocation)
    XCTAssertEqual(invocation.authority.pullRequest, stale)
    let prepared = await invocation.prepare()

    XCTAssertEqual(prepared?.pullRequest, approved)
    // The authority read gets the pull request's base, so its branch rules are read alongside.
    let baseRefs = await authorityBaseRefs.values
    XCTAssertEqual(baseRefs, [stale.baseRefName])
    if holdingListReads {
      // The sheet is ready while the list read is still outstanding, and shows the live pull request.
      let model = await store.model(for: context.repositoryID)
      XCTAssertEqual(model?.lists[.initial]?.value, [approved])
      await list.release()
      // The sheet's GitHub session ended when it was ready, so the read needs its own.
      for _ in 0..<1_000 where await list.statusCodes.isEmpty {
        try await Task.sleep(for: .milliseconds(5))
      }
      let statusCodes = await list.statusCodes
      XCTAssertEqual(statusCodes, [200])
    }
    let readsAfter = await list.reads
    XCTAssertLessThanOrEqual(readsAfter - readsBefore, 1)
    if holdingListReads {
      // A refresh nobody asked for only reads, so it leaves the repository to everyone else.
      let leases = await transport.leaseAcquires
      let refreshed = await coordinator.refresh(
        targetID: repositoryTargetID, recoverUnfinished: false)
      XCTAssertEqual(refreshed, .succeeded)
      let statusCodes = await list.statusCodes
      XCTAssertEqual(statusCodes, [200, 200])
      let leasesAfter = await transport.leaseAcquires
      XCTAssertEqual(leasesAfter, leases)
    }
    withExtendedLifetime(coordinator) {}
  }
}

@MainActor
final class GitHubMergePresentationCapture: GitHubWorkflowExecutorTestDouble {
  private(set) var invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation?

  override func openMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation
  ) -> GitActionResult {
    self.invocation = invocation
    return .succeeded
  }
}

actor GitHubMergeAuthorityBaseRefs {
  private(set) var values: [String?] = []
  func record(_ baseRef: String?) { values.append(baseRef) }
}

actor GitHubMergeListBox {
  private(set) var value: GitHubPullRequestSummary
  private(set) var reads = 0
  private(set) var statusCodes: [Int?] = []
  private var held = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(_ value: GitHubPullRequestSummary) { self.value = value }

  func record(_ statusCode: Int?) { statusCodes.append(statusCode) }

  func set(_ value: GitHubPullRequestSummary) { self.value = value }

  func hold() { held = true }

  func release() {
    held = false
    waiters.forEach { $0.resume() }
    waiters = []
  }

  /// Counts the read, then waits while the box is held.
  func read() async -> GitHubPullRequestSummary {
    reads += 1
    if held { await withCheckedContinuation { waiters.append($0) } }
    return value
  }
}
