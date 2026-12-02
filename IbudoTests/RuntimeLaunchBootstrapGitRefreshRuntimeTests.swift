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
      try realizeVisibleChanges(path: file.path, in: runtime)
      let changesReady = await harness.waitForChangesReceiptCount(1)
      XCTAssertTrue(changesReady)
      let initialGeneration = await harness.latestChangesGeneration()
      let actionID: ActionID = isStage ? "git.stage_file" : "git.unstage_file"
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: actionID, payload: ["path": .string(file.path)]),
          context: runtime.currentActionContext()
        ),
        .succeeded(ActionDispatchReceipt(actionID: actionID))
      )
      if isStage {
        await mutations.waitForStageCount(1)
      } else {
        await mutations.waitForUnstageCount(1)
      }
      let acquisitionCount = await harness.acquisitionCount()
      await harness.emit(.indexReplacement)
      try await Task.sleep(for: .milliseconds(350))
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
      XCTAssertTrue(request.hasChangesReceipt)
      XCTAssertGreaterThanOrEqual(
        try XCTUnwrap(request.latestChangesGeneration),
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
    try realizeVisibleChanges(path: file.path, in: runtime)
    let changesReady = await harness.waitForChangesReceiptCount(1)
    XCTAssertTrue(changesReady)
    let initialGeneration = await harness.latestChangesGeneration()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    await mutations.waitForCommitCount(1)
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
    XCTAssertTrue(request.hasChangesReceipt)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(request.latestChangesGeneration), try XCTUnwrap(initialGeneration))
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

    await harness.emit(.headReplacement)
    await harness.emit(.stashRefChanged)
    let completedPresentedEvent = await harness.waitForAcquisitionCount(
      historySelectionCount + 1)
    let presentedEventSlices = await harness.requestedSlices().last
    XCTAssertTrue(completedPresentedEvent)
    XCTAssertEqual(presentedEventSlices, Set(GitRepositoryRefreshSlice.allCases))

    runtime.selectGitPanelTab(.changes, context: runtime.currentActionContext())
    let changesSelectionCount = await harness.acquisitionCount()
    await harness.emit(.headReplacement)
    await harness.emit(.stashRefChanged)
    let completedHiddenEvent = await harness.waitForAcquisitionCount(changesSelectionCount + 1)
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

  func testHidingSidebarRejectsInFlightReceiptWhileVisibleChangesKeepsWatch() async throws {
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
    let watchStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(watchStarted)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    try renderVisibleChangesPane(in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let branchBeforeRefresh = try resolvedContext(in: runtime).snapshot?.branch.currentName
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
    await runtime.reconcileGitFocusedRepoRuntime()
    await harness.releaseHeldAcquisition()
    let refreshCompleted = await harness.waitForNoHeldAcquisition()
    XCTAssertTrue(refreshCompleted)

    XCTAssertEqual(
      try resolvedContext(in: runtime).snapshot?.branch.currentName, branchBeforeRefresh)
    let workingTreeAfter = await harness.storeModel(repoRoot: repoRoot)?.workingTreeRefresh
    let watchStartCount = await harness.watchStartCount()
    let watchStopCount = await harness.watchStopCount()
    XCTAssertNotEqual(workingTreeAfter?.refreshGeneration, workingTreeBefore?.refreshGeneration)
    XCTAssertNil(workingTreeAfter?.lastError)
    XCTAssertEqual(watchStartCount, 1)
    XCTAssertEqual(watchStopCount, 0)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    let reopened = await harness.waitForAcquisitionCount(acquisitionCount + 2)
    let reopenedWatchStartCount = await harness.watchStartCount()
    XCTAssertTrue(reopened)
    XCTAssertEqual(reopenedWatchStartCount, 1)
  }

  func testSidebarDemandReleasesForNonGitBackgroundTabAndBackgroundWorkspace() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, _ in
        return try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in await harness.startWatching() }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let initialTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    dispatch("workspace_tab.create", in: runtime)
    let backgroundTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    if runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible == true {
      let mode = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode)
      runtime.workspaceTabStore.toggleSidebarMode(mode, for: backgroundTabID)
    }
    dispatch(
      "workspace_tab.select",
      payload: ["workspace_tab_id": .string(initialTabID.rawValue)],
      in: runtime
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, initialTabID)
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let firstWatchStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(firstWatchStarted)

    dispatch("workspace_tab.toggle_files_sidebar", in: runtime)
    let nonGitReleased = await harness.waitForWatchStopCount(1)
    XCTAssertTrue(nonGitReleased)

    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let secondWatchStarted = await harness.waitForWatchStartCount(2)
    XCTAssertTrue(secondWatchStarted)
    dispatch(
      "workspace_tab.select",
      payload: ["workspace_tab_id": .string(backgroundTabID.rawValue)],
      in: runtime
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, backgroundTabID)
    XCTAssertFalse(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible ?? true)
    await runtime.reconcileGitFocusedRepoRuntime()
    let backgroundTabReleased = await harness.waitForWatchStopCount(2)
    XCTAssertTrue(backgroundTabReleased)

    dispatch(
      "workspace_tab.select",
      payload: ["workspace_tab_id": .string(initialTabID.rawValue)],
      in: runtime
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, initialTabID)
    await runtime.reconcileGitFocusedRepoRuntime()
    let thirdWatchStarted = await harness.waitForWatchStartCount(3)
    XCTAssertTrue(thirdWatchStarted)
    dispatch("workspace.create", in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let backgroundWorkspaceReleased = await harness.waitForWatchStopCount(3)
    XCTAssertTrue(backgroundWorkspaceReleased)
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
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let watchStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(watchStarted)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    dispatch("git.open_diff_pane", in: runtime)
    let acquisitionCountBeforeChanges = await harness.acquisitionCount()
    try renderVisibleChangesPane(in: runtime)
    let changesDemandRegistered = await harness.waitForAcquisitionCount(
      acquisitionCountBeforeChanges + 1)
    XCTAssertTrue(changesDemandRegistered)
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
      return XCTFail("Expected followed remote context to be unavailable.")
    }
    let resolverCallCount = await resolver.callCount()
    let watchStartCount = await harness.watchStartCount()
    let watchStopCount = await harness.watchStopCount()
    XCTAssertEqual(unavailable.reason, .remoteGitUnavailable)
    XCTAssertEqual(resolverCallCount, 1)
    XCTAssertEqual(watchStartCount, 1)
    XCTAssertEqual(watchStopCount, 0)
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

  func dispatch(
    _ actionID: ActionID,
    payload: [String: ActionPayload] = [:],
    in runtime: IbudoRuntime
  ) {
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: actionID, payload: payload),
      context: runtime.currentActionContext()
    )
  }

  func realizeVisibleChanges(path: String, in runtime: IbudoRuntime) throws {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    dispatch(
      "git.open_diff_pane",
      payload: path.isEmpty ? [:] : ["path": .string(path)],
      in: runtime
    )
    try renderVisibleChangesPane(in: runtime)
  }

  @discardableResult
  func renderVisibleChangesPane(in runtime: IbudoRuntime) throws -> PaneContentID {
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff })
    let surface = try XCTUnwrap(
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(
        for: runtime.workspaceTabStore.selectedTabID))
    let paneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let tabID = try XCTUnwrap(surface.tabID(for: pane.id))
    let request = try XCTUnwrap(surface.renderRequest(for: tabID, in: paneID))
    _ = runtime.diffPaneContentRenderer()(request)
    return pane.id
  }

  func makeCoordinatedRuntime(
    repositoryURL: URL,
    harness: RuntimeGitRefreshHarness,
    lineSink: @escaping @Sendable (String) -> Void = { _ in },
    diffSessionFactory: (any DiffRendererRuntimeSessionCreating)? = nil,
    resolver: GitFocusedRepoRuntimeResolver? = nil,
    watchLayoutResolver:
      (@Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout)? = nil,
    stageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    unstageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    commit: GitFocusedRepoRuntimeCommitMutation? = nil
  ) throws -> IbudoRuntime {
    try makeRuntime(
      defaultTerminalCWD: repositoryURL.path,
      lineSink: lineSink,
      // Mocked acquisitions must not compete with production discovery polling.
      gitFocusedRepoResolver: resolver ?? { path, requestID in
        await GitRepositoryResolver().resolve(path: path, requestID: requestID)
      },
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, requestID in
        if let watchLayoutResolver {
          return try await watchLayoutResolver(repositoryID, requestID)
        }
        return try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in
        await harness.startWatching()
      },
      gitStageFile: stageFile,
      gitUnstageFile: unstageFile,
      gitCommit: commit,
      diffSessionFactory: diffSessionFactory
    )
  }
}

actor RuntimeGitRefreshHarness {
  private var requests: [GitCoalescedRefreshRequest] = []
  private var repositoryStores: [String: GitRepositoryStore] = [:]
  private var snapshot: GitRepositorySnapshot?
  private var watches: [RuntimeGitWatch] = []
  private var holdNext = false
  private var failNext = false
  private var staleNext = false
  private var emittedSignals = 0
  private var heldContinuation: CheckedContinuation<Void, Never>?
  private let files: [GitChangedFile]

  init(
    files: [GitChangedFile] = [],
    snapshot: GitRepositorySnapshot? = nil
  ) {
    self.files = files
    self.snapshot = snapshot
  }

  func acquire(
    _ request: GitCoalescedRefreshRequest,
    store: GitRepositoryStore
  ) async -> GitRepositoryRefreshOutcome? {
    requests.append(request)
    repositoryStores[request.acquisition.repositoryID.root] = store
    let shouldFail = failNext
    failNext = false
    let shouldStale = staleNext
    staleNext = false
    if holdNext {
      holdNext = false
      await withCheckedContinuation { heldContinuation = $0 }
    }
    let storeRequest = await store.beginRefresh(
      repoRoot: request.acquisition.repositoryID.root,
      slices: request.requestedSlices
    )
    if shouldStale {
      return GitRepositoryRefreshOutcome(
        request: storeRequest,
        snapshot: nil,
        model: await store.model(for: request.acquisition.repositoryID.root),
        error: GitContractError(
          code: .staleResult,
          repoRoot: request.acquisition.repositoryID.root,
          operationFamily: .refresh,
          diagnosticCode: "git_refresh_stale",
          retrySuitability: .retryAfterUserAction,
          message: "Stale refresh result."
        )
      )
    }
    if shouldFail {
      return await store.completeRefresh(
        request: storeRequest,
        result: .failure(refreshFailedError()),
        slices: request.requestedSlices,
        ownershipLease: request.ownershipLease
      )
    }
    let snapshot =
      snapshot
      ?? GitRepositorySnapshot(
        repositoryID: request.acquisition.repositoryID,
        displayName: "project",
        branch: GitBranchSnapshot(currentName: "refresh-\(requests.count)"),
        workingTree: GitWorkingTreeSnapshot(
          statusBuckets: Array(Set(files.map(\.bucket))).sorted {
            $0.rawValue < $1.rawValue
          },
          changedFiles: files
        ),
        availability: GitRepositoryAvailability(state: .available)
      )
    return await store.completeRefresh(
      request: storeRequest,
      result: .success(snapshot),
      slices: request.requestedSlices,
      ownershipLease: request.ownershipLease
    )
  }

  func startWatching() -> RuntimeGitWatch {
    let watch = RuntimeGitWatch()
    watches.append(watch)
    return watch
  }

  func holdNextAcquisition() {
    holdNext = true
  }

  func failNextAcquisition() {
    failNext = true
  }

  func setSnapshot(_ snapshot: GitRepositorySnapshot) {
    self.snapshot = snapshot
  }

  func staleNextAcquisition() {
    staleNext = true
  }

  func releaseHeldAcquisition() {
    heldContinuation?.resume()
    heldContinuation = nil
  }

  func waitForNoHeldAcquisition(timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while heldContinuation != nil, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return heldContinuation == nil
  }

  func emit(_ signal: GitRepositoryWatchSignal) {
    emittedSignals += 1
    watches.last?.emit(.signal(signal))
  }

  func emittedSignalCount() -> Int {
    emittedSignals
  }

  func acquisitionCount() -> Int {
    requests.count
  }

  func watchStartCount() -> Int {
    watches.count
  }

  func watchStopCount() -> Int {
    watches.filter(\.wasStopped).count
  }

  func requestedSlices() -> [Set<GitRepositoryRefreshSlice>] {
    requests.map(\.requestedSlices)
  }

  func recordedRequests() -> [GitCoalescedRefreshRequest] {
    requests
  }

  func storeModel(repoRoot: String) async -> GitRepositoryStoreModel? {
    await repositoryStores[repoRoot]?.model(for: repoRoot)
  }

  func waitForAcquisitionCount(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while requests.count < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return requests.count >= count
  }

  func waitForChangesReceiptCount(
    _ count: Int,
    timeout: Duration = .seconds(2)
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while changesReceiptCount < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return changesReceiptCount >= count
  }

  func changesReceiptCountValue() -> Int {
    changesReceiptCount
  }

  func latestChangesGeneration() -> Int? {
    requests.compactMap(\.latestChangesGeneration).max()
  }

  func waitForRequest(
    operationID: GitOperationID,
    timeout: Duration = .seconds(2)
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while request(operationID: operationID) == nil, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return request(operationID: operationID) != nil
  }

  func request(operationID: GitOperationID) -> GitCoalescedRefreshRequest? {
    requests.first { $0.effect.operationIDs == [operationID] }
  }

  private var changesReceiptCount: Int {
    requests.filter { request in
      request.consumerReceipts.contains {
        if case .changesPane = $0 { return true }
        return false
      }
    }.count
  }

  func waitForWatchStartCount(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while watches.count < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return watches.count >= count
  }

  func waitForWatchStopCount(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while watches.filter(\.wasStopped).count < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return watches.filter(\.wasStopped).count >= count
  }

  nonisolated static func layout(_ repositoryID: GitRepositoryID) throws
    -> GitRepositoryWatchLayout
  {
    try GitRepositoryWatchLayout(
      repositoryID: repositoryID,
      worktreeRoot: repositoryID.root,
      worktreeGitDirectory: "\(repositoryID.root)/.git",
      commonGitDirectory: "\(repositoryID.root)/.git",
      indexPath: "\(repositoryID.root)/.git/index",
      headPath: "\(repositoryID.root)/.git/HEAD",
      refsDirectory: "\(repositoryID.root)/.git/refs",
      packedRefsPath: "\(repositoryID.root)/.git/packed-refs",
      stashRefPath: "\(repositoryID.root)/.git/refs/stash"
    )
  }
}

extension GitCoalescedRefreshRequest {
  var hasSidebarReceipt: Bool {
    consumerReceipts.contains {
      if case .sidebar = $0 { return true }
      return false
    }
  }

  var hasChangesReceipt: Bool {
    consumerReceipts.contains {
      if case .changesPane = $0 { return true }
      return false
    }
  }

  var latestChangesGeneration: Int? {
    consumerReceipts.compactMap { receipt in
      guard case .changesPane(let changes) = receipt else { return nil }
      return changes.paneAcquisitionGeneration
    }.max()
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

final class RuntimeGitWatch: GitRepositoryWatchSubscription, @unchecked Sendable {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date())
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation
  private let lock = NSLock()
  private var stopped = false

  init() {
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
  }

  func emit(_ item: GitRepositoryWatchItem) {
    continuation.yield(item)
  }

  func stop() {
    lock.withLock { stopped = true }
    continuation.finish()
  }

  var wasStopped: Bool {
    lock.withLock { stopped }
  }
}
