import Foundation
import IbudoDiffRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testCoordinatedStageAndUnstageRefreshVisibleConsumersImmediately() async throws {
    for isStage in [true, false] {
      let repo = try makeGitRepository()
      let file = GitChangedFile(
        path: "App.swift",
        status: .modified,
        stagedState: isStage ? .none : .modified,
        unstagedState: isStage ? .modified : .none,
        bucket: isStage ? .unstaged : .staged
      )
      let harness = RuntimeGitRefreshHarness(files: [file])
      let mutations = DeferredGitMutationService()
      let trace = InMemoryTraceLineSink()
      let runtime = try makeCoordinatedRuntime(
        repositoryURL: repo,
        harness: harness,
        lineSink: trace.enqueue,
        stageFile: { request in try await mutations.stage(request) },
        unstageFile: { request in try await mutations.unstage(request) }
      )

      await runtime.reconcileGitFocusedRepoRuntime()
      dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
      let sidebarReady = await harness.waitForAcquisitionCount(1)
      XCTAssertTrue(sidebarReady)
      try await realizeVisibleDiff(path: file.path, in: runtime)
      let changesReady = await harness.waitForDiffReceiptCount(1)
      XCTAssertTrue(changesReady)
      let initialGeneration = await harness.latestDiffGeneration()
      let actionID: ActionID = isStage ? "git.stage_file" : "git.unstage_file"
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: actionID, payload: ["path": .string(file.path)]),
          context: runtime.currentActionContext()
        ),
        .succeeded(ActionDispatchReceipt(actionID: actionID))
      )
      if isStage {
        try await mutations.waitForStageCount(1)
      } else {
        try await mutations.waitForUnstageCount(1)
      }
      let acquisitionCount = await harness.acquisitionCount()
      await harness.emit(.indexReplacement)
      try await Task.sleep(for: .milliseconds(40))
      let acquisitionCountWhileSuspended = await harness.acquisitionCount()
      XCTAssertEqual(acquisitionCountWhileSuspended, acquisitionCount)
      let mutationRequest: GitFocusedRepoRuntimeFileMutationRequest
      if isStage {
        let requests = await mutations.stageRequests()
        mutationRequest = try XCTUnwrap(requests.first)
      } else {
        let requests = await mutations.unstageRequests()
        mutationRequest = try XCTUnwrap(requests.first)
      }

      if isStage {
        await mutations.completeStage(
          at: 0,
          with: .success(GitOperationCompletion(refreshDomains: [.status]))
        )
      } else {
        await mutations.completeUnstage(
          at: 0,
          with: .success(GitOperationCompletion(refreshDomains: [.status]))
        )
      }

      let refreshed = await waitUntilGitContext {
        trace.lines.contains {
          $0.contains("\"name\":\"git.refresh.completed\"")
            && $0.contains("\"operation.id\":\"\(mutationRequest.operationID.rawValue)\"")
        }
      }
      XCTAssertTrue(refreshed, isStage ? "stage" : "unstage")
      let completedRequest = await harness.request(operationID: mutationRequest.operationID)
      let request = try XCTUnwrap(completedRequest)
      XCTAssertEqual(request.requestedSlices, [.workingTree])
      XCTAssertEqual(request.effect.operationIDs, [mutationRequest.operationID])
      XCTAssertEqual(request.effect.operationFamilies, [isStage ? .stage : .unstage])
      XCTAssertEqual(request.effect.triggers, [.mutation, .watcher])
      XCTAssertTrue(request.hasSidebarReceipt)
      XCTAssertTrue(request.hasDiffReceipt)
      XCTAssertGreaterThanOrEqual(
        try XCTUnwrap(request.latestDiffGeneration),
        try XCTUnwrap(initialGeneration)
      )
      let emittedSignalCount = await harness.emittedSignalCount()
      XCTAssertEqual(emittedSignalCount, 1)
      XCTAssertTrue(
        trace.lines.contains {
          $0.contains("\"name\":\"git.refresh.completed\"")
            && $0.contains(
              "\"operation.family\":\"\(isStage ? "stage" : "unstage")\"")
        })
      try? FileManager.default.removeItem(at: repo)
    }
  }

  func testCoordinatedCommitPreservesExactDomainsAndRefreshesVisibleConsumers()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let file = GitChangedFile(
      path: "App.swift",
      status: .modified,
      stagedState: .modified,
      bucket: .staged
    )
    let harness = RuntimeGitRefreshHarness(files: [file])
    let mutations = DeferredGitMutationService()
    let trace = InMemoryTraceLineSink()
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      lineSink: trace.enqueue,
      commit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let sidebarReady = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(sidebarReady)
    runtime.selectGitPanelTab(.history, context: runtime.currentActionContext())
    // A commit refreshes history only once the store holds a successful history slice.
    let historyMaterialized = await harness.waitForStoreModel(repoRoot: repoRoot) {
      $0.refreshState(for: .history).hasSuccessfulValue
    }
    XCTAssertTrue(historyMaterialized)
    try await realizeVisibleDiff(path: file.path, in: runtime)
    let changesReady = await harness.waitForDiffReceiptCount(1)
    XCTAssertTrue(changesReady)
    let initialGeneration = await harness.latestDiffGeneration()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    try await mutations.waitForCommitCount(1)
    let commitRequests = await mutations.commitRequests()
    let mutationRequest = try XCTUnwrap(commitRequests.first)
    await mutations.completeCommit(
      at: 0,
      with: .success(
        GitOperationCompletion(refreshDomains: [.branch, .status, .history])
      )
    )

    let refreshed = await harness.waitForRequest(operationID: mutationRequest.operationID)
    XCTAssertTrue(refreshed)
    let completedRequest = await harness.request(operationID: mutationRequest.operationID)
    let request = try XCTUnwrap(completedRequest)
    XCTAssertEqual(request.requestedSlices, [.branch, .workingTree, .history])
    XCTAssertEqual(request.effect.operationIDs, [mutationRequest.operationID])
    XCTAssertEqual(request.effect.operationFamilies, [.commit])
    XCTAssertEqual(request.effect.triggers, [.mutation])
    XCTAssertTrue(request.hasSidebarReceipt)
    XCTAssertTrue(request.hasDiffReceipt)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(request.latestDiffGeneration), try XCTUnwrap(initialGeneration))
    let emittedSignalCount = await harness.emittedSignalCount()
    XCTAssertEqual(emittedSignalCount, 0)
    XCTAssertTrue(
      trace.lines.contains {
        $0.contains("\"name\":\"git.refresh.completed\"")
          && $0.contains("\"operation.family\":\"commit\"")
          && $0.contains("\"refresh.slices\":\"branch,history,working_tree\"")
      })
  }

  func testGitPanelTabInteractionReconcilesPresentedWatcherSlices() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let harness = RuntimeGitRefreshHarness()
    // The coalescing window only closes when the test advances it, so both signals of a pair
    // are queued before the refresh fires, however slowly they are delivered.
    let scheduler = ManualGitRefreshCoalescerScheduler()
    GitRefreshCoalescer.defaultSchedulerForTesting = scheduler
    defer { GitRefreshCoalescer.defaultSchedulerForTesting = nil }
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let toggleResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      toggleResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_git_sidebar"))
    )
    XCTAssertEqual(runtime.currentActionContext().activePanelMode, .git)
    let startedWatch = await harness.waitForWatchStartCount(1)
    let completedCatchUp = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(startedWatch)
    XCTAssertTrue(completedCatchUp)

    let catchUpCount = await harness.acquisitionCount()
    runtime.selectGitPanelTab(.history, context: runtime.currentActionContext())
    let completedHistorySelection = await harness.waitForAcquisitionCount(catchUpCount + 1)
    XCTAssertTrue(completedHistorySelection)
    let historySelectionCount = await harness.acquisitionCount()
    XCTAssertEqual(historySelectionCount, catchUpCount + 1)

    let selectionRefreshSettled = await harness.waitForIdle()
    XCTAssertTrue(selectionRefreshSettled)
    await harness.emit(.headReplacement)
    await harness.emit(.stashRefChanged)
    let presentedEventsQueued = await harness.waitForStoreModel(repoRoot: repoRoot) {
      $0.invalidatedSlices.isSuperset(of: [.history, .stash])
    }
    XCTAssertTrue(presentedEventsQueued)
    await scheduler.advance()
    let completedPresentedEvent = await harness.waitForAcquisitionCount(
      historySelectionCount + 1)
    let presentedEventSlices = await harness.requestedSlices().last
    XCTAssertTrue(completedPresentedEvent)
    XCTAssertEqual(presentedEventSlices, Set(GitRepositoryRefreshSlice.allCases))

    let presentedRefreshSettled = await harness.waitForIdle()
    XCTAssertTrue(presentedRefreshSettled)
    runtime.selectGitPanelTab(.diff, context: runtime.currentActionContext())
    await runtime.reconcileGitFocusedRepoRuntime()
    let diffSelectionCount = await harness.acquisitionCount()
    await harness.emit(.headReplacement)
    await harness.emit(.stashRefChanged)
    let hiddenEventsQueued = await harness.waitForStoreModel(repoRoot: repoRoot) {
      $0.invalidatedSlices.isSuperset(of: [.history, .stash])
    }
    XCTAssertTrue(hiddenEventsQueued)
    await scheduler.advance()
    let completedHiddenEvent = await harness.waitForAcquisitionCount(diffSelectionCount + 1)
    let hiddenEventSlices = await harness.requestedSlices().last
    let hiddenInvalidations = await harness.storeModel(repoRoot: repoRoot)?.invalidatedSlices
    XCTAssertTrue(completedHiddenEvent)
    XCTAssertEqual(hiddenEventSlices, [.branch, .workingTree, .history])
    XCTAssertEqual(hiddenInvalidations, [.stash])

    let historyRevisitStartCount = await harness.acquisitionCount()
    runtime.selectGitPanelTab(.history, context: runtime.currentActionContext())
    let completedHistoryRevisit = await harness.waitForAcquisitionCount(
      historyRevisitStartCount + 1)
    try? await Task.sleep(for: .milliseconds(50))
    let historyRevisitCount = await harness.acquisitionCount()
    let revisitInvalidations = await harness.storeModel(repoRoot: repoRoot)?.invalidatedSlices
    XCTAssertTrue(completedHistoryRevisit)
    XCTAssertEqual(historyRevisitCount, historyRevisitStartCount + 1)
    XCTAssertEqual(revisitInvalidations, [])
  }

  func testHidingSidebarMidRefreshStillPublishesItAndKeepsTheWatch() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    // The metadata watch, then the panel's working tree reopens it.
    let watchStarted = await harness.waitForWatchStartCount(2)
    XCTAssertTrue(watchStarted)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    try await renderVisibleDiffPane(in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    // The diff pane's own catch-up must finish first, or it could take the hold meant for the refresh.
    let diffCaughtUp = await harness.waitForDiffReceiptCount(1)
    XCTAssertTrue(diffCaughtUp)
    let setupSettled = await harness.waitForIdle()
    XCTAssertTrue(setupSettled)
    let acquisitionCount = await harness.acquisitionCount()
    let workingTreeBefore = await harness.storeModel(repoRoot: repoRoot)?.workingTreeRefresh
    await harness.holdNextAcquisition()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )
    let refreshStarted = await harness.waitForAcquisitionCount(acquisitionCount + 1)
    XCTAssertTrue(refreshStarted)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    // A reconcile that queued a refresh would wait on the held one, so it runs beside the release.
    let hiddenReconcile = Task { @MainActor in await runtime.reconcileGitFocusedRepoRuntime() }
    await harness.releaseHeldAcquisition()
    await hiddenReconcile.value
    let refreshCompleted = await harness.waitForNoHeldAcquisition()
    XCTAssertTrue(refreshCompleted)
    // The sidebar demand outlives the panel (metadata stays live), so the result still reaches it.
    let heldBranch = "refresh-\(acquisitionCount + 1)"
    let published = await waitUntilGitContext {
      (try? resolvedContext(in: runtime).snapshot?.branch.currentName) == heldBranch
    }
    XCTAssertTrue(published)
    let workingTreeAfter = await harness.storeModel(repoRoot: repoRoot)?.workingTreeRefresh
    let watchStartCount = await harness.watchStartCount()
    let watchStopCount = await harness.watchStopCount()
    XCTAssertNotEqual(workingTreeAfter?.refreshGeneration, workingTreeBefore?.refreshGeneration)
    XCTAssertNil(workingTreeAfter?.lastError)
    XCTAssertEqual(watchStartCount, 2, "the metadata watch, then the working-tree one")
    XCTAssertEqual(watchStopCount, 1, "the Changes demand keeps the working-tree watch")

    // The result is already current, so showing the panel again has nothing to catch up. A watch
    // signal afterwards is the barrier: its refresh must be the next one, not a context catch-up.
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    await harness.emit(.headReplacement)
    let signalRefreshStarted = await harness.waitForAcquisitionCount(acquisitionCount + 2)
    XCTAssertTrue(signalRefreshStarted)
    let settled = await harness.waitForIdle()
    XCTAssertTrue(settled)
    let requests = await harness.recordedRequests()
    let finalWatchStartCount = await harness.watchStartCount()
    XCTAssertEqual(requests.count, acquisitionCount + 2)
    XCTAssertFalse(requests.dropFirst(acquisitionCount + 1).first?.effect.triggers.contains(.context) ?? true)
    XCTAssertEqual(finalWatchStartCount, 2)
  }

  func testWatchScopeFollowsTheGitPanel() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchStarter: { _, scope in await harness.startWatching(scope: scope) }
    )

    // The active tab's repository is watched for metadata with every panel closed.
    await runtime.reconcileGitFocusedRepoRuntime()
    let metadataStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(metadataStarted)
    var scopes = await harness.watchScopes()
    XCTAssertEqual(scopes, [.metadata])

    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let gitPanelStarted = await harness.waitForWatchStartCount(2)
    XCTAssertTrue(gitPanelStarted)
    scopes = await harness.watchScopes()
    XCTAssertEqual(scopes, [.metadata, .all])
    let replaced = await harness.waitForWatchStopCount(1)
    XCTAssertTrue(replaced, "one watch per repository")

    dispatch("workspace_tab.toggle_files_sidebar", in: runtime)
    let filesPanelStarted = await harness.waitForWatchStartCount(3)
    XCTAssertTrue(filesPanelStarted)
    scopes = await harness.watchScopes()
    XCTAssertEqual(scopes, [.metadata, .all, .metadata])
  }

  func testOpenPaletteAddsTheWorkingTreeToTheWatchUntilItCloses() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchStarter: { _, scope in await harness.startWatching(scope: scope) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let metadataStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(metadataStarted)

    let opened = await runtime.gitRuntimeCoordinator.paletteVisibilityChanged(isOpen: true)
    XCTAssertFalse(opened, "a resolved repository needs no new resolve")
    var scopes = await harness.watchScopes()
    XCTAssertEqual(scopes, [.metadata, .all])

    let closed = await runtime.gitRuntimeCoordinator.paletteVisibilityChanged(isOpen: false)
    XCTAssertFalse(closed)
    scopes = await harness.watchScopes()
    XCTAssertEqual(scopes, [.metadata, .all, .metadata])
  }

  func testFollowedRemoteReleasesSidebarButKeepsVisibleCapturedChangesDemand() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let harness = RuntimeGitRefreshHarness()
    let resolver = RuntimeGitResolverRecorder(repoRoot: repoRoot)
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      resolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let metadataWatchStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(metadataWatchStarted)
    // Showing the panel adds the working tree, which reopens the one watch with the wider scope.
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let watchStarted = await harness.waitForWatchStartCount(2)
    XCTAssertTrue(watchStarted)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    dispatch("git.open_diff_pane", in: runtime)
    let acquisitionCountBeforeChanges = await harness.acquisitionCount()
    try await renderVisibleDiffPane(in: runtime)
    try refocusLastTerminal(in: runtime)
    let diffDemandRegistered = await harness.waitForAcquisitionCount(
      acquisitionCountBeforeChanges + 1)
    XCTAssertTrue(diffDemandRegistered)
    await runtime.reconcileGitFocusedRepoRuntime()

    let terminal = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == "pane-1" }
    )
    let remoteTerminal = PaneContentRecord(
      id: terminal.id,
      displayIndex: terminal.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
        reportedRemoteCWD: RemoteLocation(
          authority: "prod",
          path: "/srv/app",
          trust: .reported
        )
      ),
      fallbackTitle: "ssh prod"
    )
    _ = runtime.workspaceTabStore.replacePaneContent(
      terminal.id,
      with: remoteTerminal,
      in: runtime.workspaceTabStore.selectedTabID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    guard case .unavailable(let unavailable) = try focusedGitModel(in: runtime).state else {
      return XCTFail("Expected followed remote context to be unavailable: \(String(describing: try? focusedGitModel(in: runtime).state)) selected=\(String(describing: runtime.currentActionContext().selectedPane?.kind))")
    }
    let resolverCallCount = await resolver.callCount()
    let watchStartCount = await harness.watchStartCount()
    let watchStopCount = await harness.watchStopCount()
    XCTAssertEqual(unavailable.reason, .remoteGitUnavailable)
    XCTAssertEqual(resolverCallCount, 1)
    XCTAssertEqual(watchStartCount, 2, "the metadata watch, then the working-tree one")
    XCTAssertEqual(watchStopCount, 1, "only the metadata watch was replaced; the Changes demand keeps the other")
  }

  func testCoordinatedPublicationRejectsEverySidebarReceiptIdentityMismatch() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)

    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let model = try focusedGitModel(in: runtime)
    let originalBranch = context.snapshot?.branch.currentName
    let otherRoot = "/private/tmp/ibudo-receipt-other"
    let mismatches = [
      try GitSidebarRefreshReceipt(
        workspaceID: "other-workspace",
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID,
        resolvedContextGeneration: context.contextGeneration,
        terminalProviderGeneration: context.terminalProviderGeneration,
        repositoryID: context.repositoryID,
        repoRoot: context.repoRoot
      ),
      try GitSidebarRefreshReceipt(
        workspaceID: context.workspaceID,
        workspaceTabID: "other-tab",
        sourcePaneContentID: context.sourcePaneContentID,
        resolvedContextGeneration: context.contextGeneration,
        terminalProviderGeneration: context.terminalProviderGeneration,
        repositoryID: context.repositoryID,
        repoRoot: context.repoRoot
      ),
      try GitSidebarRefreshReceipt(
        workspaceID: context.workspaceID,
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: "other-pane",
        resolvedContextGeneration: context.contextGeneration,
        terminalProviderGeneration: context.terminalProviderGeneration,
        repositoryID: context.repositoryID,
        repoRoot: context.repoRoot
      ),
      try GitSidebarRefreshReceipt(
        workspaceID: context.workspaceID,
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID,
        resolvedContextGeneration: context.contextGeneration + 1,
        terminalProviderGeneration: context.terminalProviderGeneration,
        repositoryID: context.repositoryID,
        repoRoot: context.repoRoot
      ),
      try GitSidebarRefreshReceipt(
        workspaceID: context.workspaceID,
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID,
        resolvedContextGeneration: context.contextGeneration,
        terminalProviderGeneration: (context.terminalProviderGeneration ?? 0) + 1,
        repositoryID: context.repositoryID,
        repoRoot: context.repoRoot
      ),
      try GitSidebarRefreshReceipt(
        workspaceID: context.workspaceID,
        workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID,
        resolvedContextGeneration: context.contextGeneration,
        terminalProviderGeneration: context.terminalProviderGeneration,
        repositoryID: GitRepositoryID(root: otherRoot),
        repoRoot: otherRoot
      ),
    ]
    let outcome = GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: context.repoRoot,
        requestID: GitRequestID("receipt-mismatch"),
        refreshGeneration: 100
      ),
      snapshot: snapshot(repoRoot: context.repoRoot, branch: "stale"),
      model: nil,
      error: nil
    )

    // A matching watcher refresh names one file, so a later change to every file shows in the log.
    model.publishCoordinatedRefresh(
      GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: context.repoRoot, requestID: GitRequestID("named"), refreshGeneration: 99),
        snapshot: context.snapshot, model: nil, error: nil),
      receipt: try XCTUnwrap(model.sidebarReceipt(for: context)),
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.workingTree], triggers: [.watcher], requestCount: 1,
        changedPaths: .paths(["named.txt"])),
      slices: [.workingTree]
    )
    let scoped = try XCTUnwrap(try resolvedContext(in: runtime).contentChanges)
    XCTAssertLessThan(scoped.lastChange(of: "unnamed.txt"), scoped.version)

    for receipt in mismatches {
      model.publishCoordinatedRefresh(
        outcome,
        receipt: receipt,
        effect: GitRepositoryRefreshEffect(
          repositorySlices: [.workingTree],
          triggers: [.watcher],
          requestCount: 1
        ),
        slices: [.workingTree]
      )
      XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, originalBranch)
      let log = try XCTUnwrap(try resolvedContext(in: runtime).contentChanges)
      XCTAssertEqual(
        log.lastChange(of: "unnamed.txt"), log.version,
        "a dropped refresh may have seen changes no later scoped refresh names")
    }
  }

  func testCoordinatedRefreshKeepsSafeRowsDuringManualAutomaticAndFailedRefreshes()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let initialRefreshCompleted = await harness.waitForAcquisitionCount(2)
    XCTAssertTrue(initialRefreshCompleted)
    // The harness names the branch after the acquisition that published it.
    let initialRefreshPublished = await waitUntilGitContext {
      (try? resolvedContext(in: runtime).snapshot?.branch.currentName) == "refresh-2"
    }
    XCTAssertTrue(initialRefreshPublished)
    let safeBranch = try resolvedContext(in: runtime).snapshot?.branch.currentName
    let acquisitionCount = await harness.acquisitionCount()

    await harness.holdNextAcquisition()
    await harness.failNextAcquisition()
    dispatch("git.refresh", in: runtime)
    let manualRefreshStarted = await harness.waitForAcquisitionCount(acquisitionCount + 1)
    XCTAssertTrue(manualRefreshStarted)
    XCTAssertEqual(
      try focusedGitModel(in: runtime).activeRefreshSlices,
      [.branch, .workingTree, .history]
    )
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, safeBranch)
    await harness.releaseHeldAcquisition()
    let manualRefreshCompleted = await harness.waitForNoHeldAcquisition()
    XCTAssertTrue(manualRefreshCompleted)
    let manualFailurePublished = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode)
        == "git_refresh_failed"
        && (try? focusedGitModel(in: runtime).activeRefreshSlices.isEmpty) == true
    }
    XCTAssertTrue(manualFailurePublished)
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, safeBranch)
    let manualFailureEvents = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(manualFailureEvents.first?.draft.eventType, "git.refresh.failed")

    let successfulManualCount = await harness.acquisitionCount()
    dispatch("git.refresh", in: runtime)
    let successfulManualRefresh = await harness.waitForAcquisitionCount(successfulManualCount + 1)
    XCTAssertTrue(successfulManualRefresh)
    let manualSuccessPublished = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure) == nil
        && (try? resolvedContext(in: runtime).snapshot?.branch.currentName) != safeBranch
    }
    XCTAssertTrue(manualSuccessPublished)
    let refreshedBranch = try resolvedContext(in: runtime).snapshot?.branch.currentName
    let activityCount = try runtime.activityEventStore.recent(limit: 10).count

    await harness.failNextAcquisition()
    let automaticCount = await harness.acquisitionCount()
    await harness.emit(.worktreeContent(.changed))
    let automaticRefreshCompleted = await harness.waitForAcquisitionCount(automaticCount + 1)
    XCTAssertTrue(automaticRefreshCompleted)
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, refreshedBranch)
    XCTAssertNil(try focusedGitModel(in: runtime).lastInlineFailure)
    let automaticFailureEvents = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(automaticFailureEvents.count, activityCount + 1)
    XCTAssertEqual(automaticFailureEvents.first?.draft.eventType, "git.refresh.automatic.failed")
  }
}

private actor RuntimeGitResolverRecorder {
  private let repoRoot: String
  private var calls = 0

  init(repoRoot: String) {
    self.repoRoot = repoRoot
  }

  func resolve(path: String, requestID: GitRequestID) -> GitRepositoryResolution {
    calls += 1
    return .resolved(
      root: repoRoot,
      originalPath: path,
      pathKind: .directory
    )
  }

  func callCount() -> Int {
    calls
  }
}
