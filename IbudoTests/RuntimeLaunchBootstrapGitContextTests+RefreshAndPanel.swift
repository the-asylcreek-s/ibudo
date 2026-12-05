import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testFocusedGitRefreshPopulatesSnapshotAndActionContextFlags() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          branch: "main",
          files: [
            GitChangedFile(
              path: "README.md",
              stagedState: .modified,
              unstagedState: .none,
              bucket: .staged
            )
          ]
        )
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.snapshot?.branch.currentName, "main")
    XCTAssertEqual(context.snapshot?.workingTree.changedFiles.map(\.path), ["README.md"])
    XCTAssertEqual(
      runtime.currentActionContext().repo,
      RepoActionContext(
        root: canonicalPath(repo),
        branch: "main",
        contextGeneration: context.contextGeneration,
        hasStagedChanges: true,
        sourcePaneContentID: "pane-1"
      )
    )
    let requests = await refresher.requests()
    XCTAssertEqual(requests.map(\.repoRoot), [canonicalPath(repo)])
    XCTAssertEqual(requests.first?.workspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(requests.first?.workspaceTabID, runtime.workspaceTabStore.selectedTabID)
    XCTAssertEqual(requests.first?.paneContentID, "pane-1")
    XCTAssertEqual(requests.first?.panelMode, PanelModeID.git.rawValue)
    let requestedSlices = await refresher.requestedSlices()
    XCTAssertEqual(requestedSlices, [[.branch, .workingTree]])
  }

  func testConfirmedRepositoryPublishesCachedSnapshotWhileRevalidationIsPending() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let cachedSnapshot = snapshot(repoRoot: repoRoot, branch: "cached")
    let refresher = DeferredGitRefreshService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryCacheLookup: { root in
        guard root == GitRepositoryID(root: repoRoot) else {
          return nil
        }
        return GitRepositoryStoreModel(
          repoRoot: repoRoot,
          currentSnapshot: cachedSnapshot,
          lastKnownGoodSnapshot: cachedSnapshot,
          workingTreeRefresh: GitRepositorySliceRefreshState(
            freshness: GitRepositoryStoreFreshness(lastKnownGoodUpdatedAt: Date())
          )
        )
      },
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    try await refresher.waitForRequestCount(1)

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.repoRoot, repoRoot)
    XCTAssertEqual(context.snapshot?.branch.currentName, "cached")

    await refresher.completeFirst(with: snapshot(repoRoot: repoRoot, branch: "fresh"))
    await reconcile.value
  }

  func testCwdRetargetKeepsSafeSnapshotVisibleWhileRepositoryResolutionIsPending() async throws {
    let repo = try makeGitRepository()
    let subdirectory = repo.appendingPathComponent("Sources", isDirectory: true)
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let resolver = SecondCallDeferredGitResolver(repoRoot: repoRoot)
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: repoRoot, branch: "main"),
        snapshot(repoRoot: repoRoot, branch: "main"),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      },
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: subdirectory.path),
      for: paneID
    )

    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    try await resolver.waitForDeferredRequest()

    let model = try focusedGitModel(in: runtime)
    XCTAssertTrue(model.isRetargeting)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.branch.currentName, "main")
    XCTAssertNil(runtime.currentActionContext().repo)

    await resolver.completeDeferred()
    await reconcile.value
  }

  func testManualGitRefreshUpdatesSnapshot() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: canonicalPath(repo), branch: "main"),
        snapshot(
          repoRoot: canonicalPath(repo),
          branch: "feature",
          files: [
            GitChangedFile(path: "Sources/App.swift", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.refresh")))
    let refreshed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.branch == "feature"
    }
    XCTAssertTrue(refreshed)
    XCTAssertEqual(
      try resolvedContext(in: runtime).snapshot?.workingTree.changedFiles.first?.path,
      "Sources/App.swift")
    let refreshRequests = await refresher.requests()
    XCTAssertEqual(refreshRequests.count, 2)
  }

  func testFollowedGitPanelManualRefreshRequestsAndPublishesBranchAndWorkingTree() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_git_sidebar"))
    )
    // Starting the initial refresh also requires installing the repository watch.
    let initialRefreshStarted = await waitUntilGitContext(timeout: 10) {
      traceLines.lines.contains { $0.contains("\"name\":\"git.refresh.started\"") }
    }
    guard initialRefreshStarted else {
      return XCTFail("Timed out waiting for the initial Git refresh to start")
    }
    let initialRefreshPublished = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .repositoryModel?.branchRefresh.hasSuccessfulValue == true
    }
    XCTAssertTrue(initialRefreshPublished)
    let model = try focusedGitModel(in: runtime)
    let initialBranchGeneration = try XCTUnwrap(
      model.repositoryModel?.branchRefresh.refreshGeneration
    )
    let traceStart = traceLines.lines.count

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )

    let manualRefreshPublished = await waitUntilGitContext {
      let manualLines = traceLines.lines.dropFirst(traceStart)
      return model.repositoryModel?.branchRefresh.refreshGeneration ?? -1
        > initialBranchGeneration
        && model.activeRefreshSlices.isEmpty
        && manualLines.contains {
          $0.contains("\"name\":\"git.refresh.completed\"")
            && $0.contains("\"refresh.slices\":\"branch,history,working_tree\"")
        }
    }
    XCTAssertTrue(manualRefreshPublished)
    let manualLines = traceLines.lines.dropFirst(traceStart)
    for traceName in [
      "git.sidebar.slice_refresh_started",
      "git.refresh.requested",
      "git.refresh.started",
      "git.refresh.completed",
    ] {
      XCTAssertTrue(
        manualLines.contains {
          $0.contains("\"name\":\"\(traceName)\"")
            && $0.contains("\"refresh.slices\":\"branch,history,working_tree\"")
        },
        "Missing \(traceName) with Branch, History and Working Tree"
      )
    }
    XCTAssertEqual(model.activeRefreshSlices, [])
  }

  func testGitHubTargetBecomesReadyBeforeContextRefreshCompletes() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let head = try GitObjectID(String(repeating: "1", count: 40))
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repo.path), displayName: "project",
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/main", displayName: "main",
          kind: .local, objectID: head, isCurrent: true)
      ],
      availability: GitRepositoryAvailability(state: .available))
    let harness = RuntimeGitRefreshHarness(snapshot: snapshot)
    await harness.holdNextAcquisition()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)
    let reconcile = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    let started = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(started)
    let tabID = try XCTUnwrap(runtime.currentActionContext().workspaceTab?.id)
    let readyBeforeRefresh = await waitUntilGitContext {
      guard let targetID = runtime.gitHubWorkflowCoordinator.localTargets[tabID] else {
        return false
      }
      return runtime.gitHubWorkflowCoordinator.readyTargetIDs.contains(targetID)
    }
    let model = try focusedGitModel(in: runtime)
    _ = await model.requestCoordinatedRefresh(
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.branch, .workingTree], triggers: [.watcher], requestCount: 1))
    await harness.holdNextAcquisition()
    await harness.releaseHeldAcquisition()
    let nextStarted = await harness.waitForAcquisitionCount(2)
    XCTAssertTrue(nextStarted)
    let branchUpdatedBeforeDrain = await waitUntilGitContext {
      guard let targetID = runtime.gitHubWorkflowCoordinator.localTargets[tabID],
        let target = runtime.gitHubWorkflowCoordinator.targets[targetID]
      else { return false }
      return target.localFullRef == "refs/heads/main" && target.localHeadObjectID == head
    }
    await harness.releaseHeldAcquisition()
    await reconcile.value
    XCTAssertTrue(
      readyBeforeRefresh, "GitHub readiness must not wait for the refresh queue to drain")
    XCTAssertTrue(
      branchUpdatedBeforeDrain,
      "Published branch identity must update before the refresh queue drains")
  }

  func testContextRefreshRevalidatesCachedFailureUntilItsNewResultArrives() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)
    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let ready = await harness.waitForAcquisitionCount(2)
    XCTAssertTrue(ready)
    let model = try focusedGitModel(in: runtime)
    let effect = GitRepositoryRefreshEffect(
      repositorySlices: [.branch, .workingTree], triggers: [.context], requestCount: 1)
    await harness.failNextAcquisition()
    _ = await model.requestCoordinatedRefresh(effect: effect)
    XCTAssertEqual(model.repositoryModel?.workingTreeRefresh.state, .failed)
    XCTAssertNotNil(model.state.resolvedContext?.snapshot)

    await harness.holdNextAcquisition()
    let count = await harness.acquisitionCount()
    let refresh = Task { await model.requestCoordinatedRefresh(effect: effect) }
    let started = await harness.waitForAcquisitionCount(count + 1)
    XCTAssertTrue(started)
    let transient = nativeWorkspaceTabGitPanelTransientState(
      tabID: model.workspaceTabID, runtime: runtime)
    XCTAssertEqual(transient.workingTreeRefreshPhase, .revalidating)
    let panel = GitPanelModel(
      state: GitFocusedRepoPanelState(state: model.state), transient: transient)
    XCTAssertNil(panel.workingTreeRefreshMessage)
    await harness.releaseHeldAcquisition()
    _ = await refresh.value
    XCTAssertTrue(model.activeRefreshSlices.isEmpty)
    XCTAssertEqual(model.repositoryModel?.workingTreeRefresh.state, .idle)
  }

  func testFreshChangesTabManualFullRefreshAcceptsOnlyAcquiredSlices() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let initialRefreshCompleted = await harness.waitForAcquisitionCount(2)
    XCTAssertTrue(initialRefreshCompleted)
    let model = try focusedGitModel(in: runtime)

    let acceptance = await model.requestCoordinatedRefresh(
      effect: GitRefreshRoutingPolicy.manualFullRefreshEffect()
    )
    let requestedSlices = await harness.requestedSlices().last

    // The Changes tab presents history for the scope menu's Commits list.
    XCTAssertEqual(requestedSlices, [.branch, .workingTree, .history])
    XCTAssertTrue(acceptance.accepted)
    XCTAssertNil(acceptance.diagnosticCode)
  }

  func testMaterializedManualFullRefreshUsesOneSliceSetAcrossModelAndAcquisition() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      lineSink: traceLines.enqueue
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let initialRefreshCompleted = await harness.waitForAcquisitionCount(2)
    XCTAssertTrue(initialRefreshCompleted)
    let historyStartCount = await harness.acquisitionCount()
    runtime.selectGitPanelTab(.history, context: runtime.currentActionContext())
    let historyRefreshCompleted = await harness.waitForAcquisitionCount(historyStartCount + 1)
    XCTAssertTrue(historyRefreshCompleted)
    let historyPublished = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).repositoryModel?.historyRefresh.hasSuccessfulValue) == true
    }
    XCTAssertTrue(historyPublished)
    runtime.selectGitPanelTab(.diff, context: runtime.currentActionContext())
    let model = try focusedGitModel(in: runtime)

    let acceptance = await model.requestCoordinatedRefresh(
      effect: GitRefreshRoutingPolicy.manualFullRefreshEffect()
    )
    let requestedMaterializedSlices = await harness.requestedSlices().last
    XCTAssertTrue(acceptance.accepted)
    XCTAssertEqual(requestedMaterializedSlices, Set(GitRepositoryRefreshSlice.allCases))

    await harness.holdNextAcquisition()
    let traceStart = traceLines.lines.count
    let manualStartCount = await harness.acquisitionCount()
    model.refreshFromUserAction()
    let manualRefreshStarted = await harness.waitForAcquisitionCount(manualStartCount + 1)
    XCTAssertTrue(manualRefreshStarted)

    let expectedSlices = Set(GitRepositoryRefreshSlice.allCases)
    let requestedManualSlices = await harness.requestedSlices().last
    XCTAssertEqual(model.activeRefreshSlices, expectedSlices)
    XCTAssertEqual(requestedManualSlices, expectedSlices)
    XCTAssertTrue(
      traceLines.lines.dropFirst(traceStart).contains {
        $0.contains("\"name\":\"git.sidebar.slice_refresh_started\"")
          && $0.contains("\"refresh.slices\":\"branch,history,stash,working_tree\"")
      }
    )

    await harness.releaseHeldAcquisition()
    let heldAcquisitionFinished = await harness.waitForNoHeldAcquisition()
    XCTAssertTrue(heldAcquisitionFinished)
    let refreshFinished = await waitUntilGitContext {
      model.activeRefreshSlices.isEmpty
    }
    XCTAssertTrue(refreshFinished)
  }

  func testRetargetDuringSliceResolutionRejectsStaleSidebarRefreshState() async throws {
    let gate = DeferredGitRefreshResolution()
    let traceLines = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    let completion = GitOperationCompletion(refreshDomains: [])
    let model = GitFocusedRepoRuntimeModel(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      resolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      },
      cacheLookup: { _ in nil },
      refresher: { _ in
        fatalError("Legacy refresher should not run")
      },
      coordinatedRefresh: { _, effect, _, onResolvedSlices in
        await gate.suspend()
        onResolvedSlices(effect.requestedSlices(materializedSlices: []))
        await gate.markCompleted()
        return GitFocusedRepoRefreshAcceptance(accepted: true, diagnosticCode: nil)
      },
      stageFile: { _ in completion },
      unstageFile: { _ in completion },
      stageFiles: { _ in completion },
      unstageFiles: { _ in completion },
      stageAll: { _ in completion },
      unstageAll: { _ in completion },
      commit: { _ in completion },
      traceRecorder: traceRecorder,
      recordActivity: nil
    )

    _ = await model.retargetAndResolve(gitTarget(localCWD: "/repo-one"))
    let traceStart = traceLines.lines.count
    model.refreshFromUserAction()
    try await gate.waitUntilSuspended()

    _ = await model.retargetAndResolve(gitTarget(localCWD: "/repo-two"))
    await gate.resume()
    try await gate.waitUntilCompleted()

    XCTAssertEqual(model.state.resolvedContext?.repoRoot, "/repo-two")
    XCTAssertEqual(model.activeRefreshSlices, [])
    XCTAssertFalse(
      traceLines.lines.dropFirst(traceStart).contains {
        $0.contains("\"name\":\"git.sidebar.slice_refresh_started\"")
      }
    )
  }

  func testHistorySelectionAndManualRefreshRequestOnlyRequiredSlices() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: repoRoot, branch: "main"),
        snapshot(repoRoot: repoRoot, branch: "main"),
        snapshot(repoRoot: repoRoot, branch: "main"),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    try focusedGitModel(in: runtime).selectPanelTab(.history)
    var historyRequestCount = await refresher.requestedSlices().count
    for _ in 0..<200 where historyRequestCount < 2 {
      try? await Task.sleep(nanoseconds: 10_000_000)
      historyRequestCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(historyRequestCount, 2)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )
    var manualRequestCount = await refresher.requestedSlices().count
    for _ in 0..<200 where manualRequestCount < 3 {
      try? await Task.sleep(nanoseconds: 10_000_000)
      manualRequestCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(manualRequestCount, 3)
    let slices = await refresher.requestedSlices()
    XCTAssertEqual(slices[0], [.branch, .workingTree])
    XCTAssertEqual(slices[1], [.history, .stash])
    XCTAssertEqual(slices[2], Set(GitRepositoryRefreshSlice.allCases))
  }

  func testPanelTabSelectionInvalidatesObservation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    model.selectPanelTab(.history)
    let historyLoaded = await waitUntilGitContext {
      model.activeRefreshSlices.isEmpty
    }
    XCTAssertTrue(historyLoaded)
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(model.selectedPanelTab, .history)
    let invalidated = expectation(description: "Git panel presentation invalidated")
    withObservationTracking {
      _ = model.selectedPanelTab
    } onChange: {
      invalidated.fulfill()
    }

    model.selectPanelTab(.diff)

    await fulfillment(of: [invalidated], timeout: 1)
    XCTAssertEqual(model.selectedPanelTab, .diff)
  }

  func testStageFileDispatchesMutationAndRefreshesStatus() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.stage_file")))
    let staged = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(staged)
    let stageRequests = await mutations.stageRequests()
    XCTAssertEqual(stageRequests.map(\.file.path), ["README.md"])
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.pendingOperations, [])
  }

  func testMutationRevalidationKeepsCachedWorkingTreePresentationStable() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let refresher = DeferredGitRefreshService()
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )

    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    try await refresher.waitForRequestCount(1)
    await refresher.completeFirst(
      with: snapshot(
        repoRoot: repoRoot,
        files: [
          GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
        ]
      )
    )
    await reconcile.value

    let snapshotPublished = await waitUntilGitContext {
      (try? resolvedContext(in: runtime).snapshot?.workingTree.changedFiles)
        == [GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)]
    }
    XCTAssertTrue(snapshotPublished)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    try await refresher.waitForRequestCount(1)

    let model = try focusedGitModel(in: runtime)
    XCTAssertTrue(model.activeRefreshSlices.isEmpty)
    XCTAssertEqual(
      try resolvedContext(in: runtime).snapshot?.workingTree.changedFiles.map(\.path),
      ["README.md"]
    )

    await refresher.completeFirst(
      with: snapshot(
        repoRoot: repoRoot,
        files: [GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)]
      )
    )
  }

  func testStageAllDispatchesBulkMutationAndRefreshesStatus() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(
              path: "README.md",
              stagedState: .modified,
              unstagedState: .none,
              bucket: .staged
            )
          ]
        ),
      ]
    )
    let bulkCalls = GitBulkCallCounter()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageAll: { _ in
        await bulkCalls.recordStageAll()
        return GitOperationCompletion(refreshDomains: [.status])
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_all"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "git.stage_all")))
    let staged = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(staged)
    let stageAllCount = await bulkCalls.stageAllCount()
    XCTAssertEqual(stageAllCount, 1)
  }

  func testConflictRowStageDispatchesMutationAndUnstageStaysBlocked() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(
              path: "README.md",
              status: .conflicted,
              stagedState: .conflicted,
              unstagedState: .conflicted,
              bucket: .conflicted
            )
          ]
        )
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) },
      gitUnstageFile: { request in try await mutations.unstage(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let unstageResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )
    let stageResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )

    let unavailable = ActionUnavailable(
      reason: "Resolve the Git conflict before staging or unstaging this file.",
      diagnosticCode: "conflicted_git_file_selection"
    )
    XCTAssertEqual(stageResult, .succeeded(ActionDispatchReceipt(actionID: "git.stage_file")))
    XCTAssertEqual(unstageResult, .unavailable(unavailable))
    let stageRecorded = await mutations.waitForStageCount(1)
    XCTAssertTrue(stageRecorded)
    let stageRequests = await mutations.stageRequests()
    let unstageRequests = await mutations.unstageRequests()
    XCTAssertEqual(stageRequests.map(\.file.path), ["README.md"])
    XCTAssertEqual(unstageRequests, [])
  }

  private func gitTarget(localCWD: String) -> GitFocusedRepoTarget {
    GitFocusedRepoTarget(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      sourcePaneTitle: "Terminal",
      sourcePaneIndex: 0,
      localCWD: localCWD,
      cwdSource: .shellReported,
      terminalProviderGeneration: 1
    )
  }
}

private actor DeferredGitRefreshResolution {
  private var continuation: CheckedContinuation<Void, Never>?
  private var completed = false

  func suspend() async {
    await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilSuspended(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("refresh resolution to suspend", file: file, line: line) {
      continuation != nil
    }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }

  func markCompleted() {
    completed = true
  }

  func waitUntilCompleted(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("refresh resolution to complete", file: file, line: line) {
      completed
    }
  }
}

private actor SecondCallDeferredGitResolver {
  private let repoRoot: String
  private var callCount = 0
  private var deferredContinuation: CheckedContinuation<GitRepositoryResolution, Never>?

  init(repoRoot: String) {
    self.repoRoot = repoRoot
  }

  func resolve(path: String, requestID: GitRequestID) async -> GitRepositoryResolution {
    callCount += 1
    if callCount == 1 {
      return .resolved(root: repoRoot, originalPath: path, pathKind: .repositoryRoot)
    }
    return await withCheckedContinuation { continuation in
      deferredContinuation = continuation
    }
  }

  func waitForDeferredRequest(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("the deferred resolve request", file: file, line: line) {
      deferredContinuation != nil
    }
  }

  func completeDeferred() {
    deferredContinuation?.resume(
      returning: .resolved(
        root: repoRoot,
        originalPath: repoRoot,
        pathKind: .directory
      )
    )
    deferredContinuation = nil
  }
}

private actor DeferredGitRefreshService {
  private struct Pending {
    let request: GitFocusedRepoRuntimeRefreshRequest
    let continuation: CheckedContinuation<GitRepositoryRefreshOutcome, Never>
  }

  private var pending: [Pending] = []

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) async
    -> GitRepositoryRefreshOutcome
  {
    await withCheckedContinuation { continuation in
      pending.append(Pending(request: request, continuation: continuation))
    }
  }

  func waitForRequestCount(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("\(count) refresh request(s)", file: file, line: line) {
      pending.count >= count
    }
  }

  func completeFirst(with snapshot: GitRepositorySnapshot) {
    guard !pending.isEmpty else {
      return
    }
    let pending = pending.removeFirst()
    let request = GitRefreshRequest(
      repoRoot: pending.request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: 1,
      operationID: pending.request.operationID,
      workspaceID: pending.request.workspaceID,
      workspaceTabID: pending.request.workspaceTabID,
      paneContentID: pending.request.sourcePaneContentID,
      panelMode: pending.request.panelMode.rawValue,
      diffSource: pending.request.diffSource
    )
    pending.continuation.resume(
      returning: GitRepositoryRefreshOutcome(
        request: request,
        snapshot: snapshot,
        model: GitRepositoryStoreModel(
          repoRoot: request.repoRoot,
          currentSnapshot: snapshot,
          lastKnownGoodSnapshot: snapshot
        ),
        error: nil
      )
    )
  }
}

private actor GitBulkCallCounter {
  private var stageAllCalls = 0

  func recordStageAll() {
    stageAllCalls += 1
  }

  func stageAllCount() -> Int {
    stageAllCalls
  }
}
