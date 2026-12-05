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
  func testAmendCapturesHeadAndUsesCommitMutationPipeline() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let head = GitHistoryEntry(objectID: try GitObjectID(String(repeating: "a", count: 40)),
      authorName: "Test", subject: "Previous subject")
    let refresher = RecordingGitRefreshService(snapshots: [
      snapshot(repoRoot: canonicalPath(repo), branch: "main", latestCommit: head,
        files: [GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)]),
      snapshot(repoRoot: canonicalPath(repo), branch: "main", latestCommit: head),
    ])
    let trace = InMemoryTraceLineSink()
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path, lineSink: trace.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) })
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.amend", payload: ["message": .string("Amended subject")]),
      context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "git.amend")))
    let completed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(completed)
    let requests = await mutations.commitRequests()
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.amend, true)
    XCTAssertEqual(requests.first?.expectedHead, head.objectID)
    XCTAssertEqual(requests.first?.expectedBranch, "main")
    XCTAssertEqual(requests.first?.message, "Amended subject")
    XCTAssertEqual(trace.lines.filter { $0.contains("git.amend.succeeded") }.count, 1)
    XCTAssertEqual(try runtime.activityEventStore.recent(limit: 20).filter { $0.draft.eventType == "git.amend.succeeded" }.count, 1)
  }

  func testFailedAmendRecordsOneOutcomeAndKeepsDraft() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let head = GitHistoryEntry(objectID: try GitObjectID(String(repeating: "a", count: 40)),
      authorName: "Test", subject: "Previous subject")
    let refresher = RecordingGitRefreshService(snapshots: [
      snapshot(repoRoot: canonicalPath(repo), branch: "main", latestCommit: head,
        files: [GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)])
    ])
    let trace = InMemoryTraceLineSink()
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path, lineSink: trace.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { _ in throw GitContractError(code: .commandFailed,
        diagnosticCode: "git_amend_head_changed", retrySuitability: .retryable, message: "HEAD changed.") })
    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.gitFocusedRepoRuntimeStore.updateCommitDraft("Keep this message", context: runtime.currentActionContext())
    _ = runtime.actionDispatcher.dispatch(ActionRequest(id: "git.amend"), context: runtime.currentActionContext())
    let completed = await waitUntilGitContext { trace.lines.contains { $0.contains("git.amend.failed") } }
    XCTAssertTrue(completed)
    XCTAssertEqual(trace.lines.filter { $0.contains("git.amend.failed") }.count, 1)
    XCTAssertEqual(try runtime.activityEventStore.recent(limit: 20).filter { $0.draft.eventType == "git.amend.failed" }.count, 1)
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "Keep this message")
  }

  func testCommitHoldsWatcherRefreshUntilAuthoritativeReconciliation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "captured",
      workingTree: GitWorkingTreeSnapshot(
        statusBuckets: [.staged],
        changedFiles: [
          GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
        ]
      ),
      availability: GitRepositoryAvailability(state: .available)
    )
    let harness = RuntimeGitRefreshHarness(snapshot: snapshot)
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, _ in
        try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in await harness.startWatching() },
      gitCommit: { request in try await mutations.commit(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let sidebarReady = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(sidebarReady)
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    try await mutations.waitForCommitCount(1)
    let acquisitionCount = await harness.acquisitionCount()

    await harness.emit(.refsChanged)
    try await Task.sleep(for: .milliseconds(350))
    let acquisitionCountWhileSuspended = await harness.acquisitionCount()
    XCTAssertEqual(acquisitionCountWhileSuspended, acquisitionCount)

    await mutations.completeCommit(
      at: 0,
      with: .success(
        GitOperationCompletion(refreshDomains: [.branch, .status, .history])
      )
    )
    let mutationRefreshCompleted = await harness.waitForAcquisitionCount(acquisitionCount + 1)
    XCTAssertTrue(mutationRefreshCompleted)
    let recordedRequests = await harness.recordedRequests()
    let refresh = try XCTUnwrap(recordedRequests.last)
    XCTAssertEqual(refresh.effect.triggers, [.mutation, .watcher])
    XCTAssertEqual(refresh.effect.operationFamilies, [.commit])
  }

  func testCreateBranchUsesCapturedRepositoryAndRefreshesAcceptedHeader() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path, lineSink: traceLines.enqueue)

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: runtime.currentActionContext()
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = runtime.currentActionContext()
    let repoRoot = canonicalPath(repo)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "git.create_branch",
        payload: [
          "repository_id": .string(repoRoot),
          "name": .string("topic"),
        ]
      ),
      context: context
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "git.create_branch"))
    )
    XCTAssertEqual(runtime.currentActionContext().repo?.branch, "topic")
    XCTAssertFalse(
      try focusedGitModel(in: runtime).isBranchMutationPending
    )
    XCTAssertNil(try focusedGitModel(in: runtime).branchSubmission)
    XCTAssertNil(try focusedGitModel(in: runtime).branchPresentation)
    XCTAssertTrue(
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.branch.operation\"")
          && $0.contains("\"result\":\"succeeded\"")
          && $0.contains("\"refresh.slices\":\"branch,history,working_tree\"")
      }
    )
  }

  func testCreateBranchRejectsCapturedContextAfterSameRepositoryReturns() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let staleContext = runtime.currentActionContext()
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: firstRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "git.create_branch",
        payload: [
          "repository_id": .string(canonicalPath(firstRepo)),
          "name": .string("stale-topic"),
        ]
      ),
      context: staleContext
    )

    XCTAssertEqual(
      result,
      .unavailable(GitBranchActionHandlers.staleContext())
    )
  }

  func testFolderMutationBatchesEligibleDescendantsAndRefreshesOnce() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: repoRoot,
          files: [
            GitChangedFile(
              path: "Sources/first.swift", unstagedState: .modified, bucket: .unstaged),
            GitChangedFile(
              path: "Sources/second.swift", unstagedState: .modified, bucket: .unstaged),
            GitChangedFile(
              path: "Sources/untracked.swift",
              status: .untracked,
              unstagedState: .untracked,
              bucket: .untracked
            ),
          ]
        ),
        snapshot(
          repoRoot: repoRoot,
          files: [
            GitChangedFile(
              path: "Sources/first.swift", stagedState: .modified, bucket: .staged),
            GitChangedFile(
              path: "Sources/second.swift", stagedState: .modified, bucket: .staged),
            GitChangedFile(
              path: "Sources/untracked.swift",
              status: .untracked,
              unstagedState: .untracked,
              bucket: .untracked
            ),
          ]
        ),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFiles: { request in try await mutations.stageFiles(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let context = runtime.currentActionContext()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "git.stage_folder",
          payload: ["path": .string("Sources"), "section": .string("tracked")]
        ),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_folder"))
    )

    let didStageFiles = await mutations.waitForStageFilesCount(1)
    XCTAssertTrue(didStageFiles)
    let stagedPaths = await mutations.stageFilesRequests().first?.files.map(\.path)
    XCTAssertEqual(stagedPaths, ["Sources/first.swift", "Sources/second.swift"])
    let settled = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(settled)
    let refreshRequestCount = await refresher.requests().count
    XCTAssertEqual(refreshRequestCount, 2)
  }

  func testDuplicatePendingRowOperationsAreRejectedBeforeSecondMutation() async throws {
    for operation in PendingGitFileOperation.allCases {
      let repo = try makeGitRepository()
      defer { try? FileManager.default.removeItem(at: repo) }
      let refresher = RecordingGitRefreshService(
        snapshots: [
          snapshot(repoRoot: canonicalPath(repo), files: [operation.initialFile]),
          snapshot(repoRoot: canonicalPath(repo), files: [operation.completedFile]),
        ]
      )
      let mutations = DeferredGitMutationService()
      let runtime = try makeRuntime(
        defaultTerminalCWD: repo.path,
        gitRepositoryRefresh: { request in await refresher.refresh(request) },
        gitStageFile: { request in try await mutations.stage(request) },
        gitUnstageFile: { request in try await mutations.unstage(request) }
      )

      await runtime.reconcileGitFocusedRepoRuntime()
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          operation.request,
          context: runtime.currentActionContext()
        ),
        .succeeded(ActionDispatchReceipt(actionID: operation.actionID)),
        operation.label
      )
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          operation.request,
          context: runtime.currentActionContext()
        ),
        .unavailable(
          ActionUnavailable(
            reason: "A Git operation is already pending for this file.",
            diagnosticCode: "git_file_operation_pending"
          )),
        operation.label
      )

      switch operation {
      case .stage:
        try await mutations.waitForStageCount(1)
        let requests = await mutations.stageRequests()
        XCTAssertEqual(requests.count, 1, operation.label)
        XCTAssertEqual(requests.map(\.file.path), ["README.md"], operation.label)
        await mutations.completeStage(
          at: 0,
          with: .success(GitOperationCompletion(refreshDomains: [.status]))
        )
      case .unstage:
        try await mutations.waitForUnstageCount(1)
        let requests = await mutations.unstageRequests()
        XCTAssertEqual(requests.count, 1, operation.label)
        XCTAssertEqual(requests.map(\.file.path), ["README.md"], operation.label)
        await mutations.completeUnstage(
          at: 0,
          with: .success(GitOperationCompletion(refreshDomains: [.status]))
        )
      }
      let cleared = await waitUntilGitContext {
        (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
      }
      XCTAssertTrue(cleared, operation.label)
    }
  }

  func testCommitDraftUpdateRequiresResolvedMatchingContextAndPreservesSameRetarget()
    async throws
  {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "  keep spacing  ",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "  keep spacing  ")

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "  keep spacing  ")
    let staleContext = runtime.currentActionContext()

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft("wrong repo", context: staleContext),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
  }

  func testCommitDraftPreservesWhenRetargetingWithinSameResolvedRepo() async throws {
    let repo = try makeGitRepository()
    let subdirectory = repo.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(
      at: subdirectory,
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    let staleContext = runtime.currentActionContext()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "draft within repo",
        context: staleContext
      ),
      .succeeded
    )

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: subdirectory.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.repoRoot, canonicalPath(repo))
    XCTAssertEqual(context.localCWD, subdirectory.path)
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "draft within repo")
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft("stale", context: staleContext),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
  }

  func testCommitDraftRestoresPerRepositoryWhenCwdReturns() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let runtime = try makeRuntime(defaultTerminalCWD: firstRepo.path)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "first draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    let firstModel = try focusedGitModel(in: runtime)
    firstModel.selectPanelTab(.history)
    firstModel.selectPanelPath("Sources/First.swift")
    firstModel.setExpandedPanelNodeIDs(["section:tracked"])
    firstModel.setPanelScrollAnchor("Sources/First.swift")

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let secondModel = try focusedGitModel(in: runtime)
    XCTAssertEqual(secondModel.commitDraft, "")
    XCTAssertEqual(secondModel.selectedPanelTab, .diff)
    XCTAssertNil(secondModel.selectedPanelPath)
    XCTAssertNil(secondModel.expandedPanelNodeIDs)
    XCTAssertNil(secondModel.panelScrollAnchor)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "second draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )

    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: firstRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    let restoredModel = try focusedGitModel(in: runtime)
    XCTAssertEqual(restoredModel.commitDraft, "first draft")
    XCTAssertEqual(restoredModel.selectedPanelTab, .history)
    XCTAssertEqual(restoredModel.selectedPanelPath, "Sources/First.swift")
    XCTAssertEqual(restoredModel.expandedPanelNodeIDs, ["section:tracked"])
    XCTAssertEqual(restoredModel.panelScrollAnchor, "Sources/First.swift")
  }

  func testCommitBlocksWithoutStagedChangesOrMessageAndClearsDraftOnSuccess() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(repoRoot: canonicalPath(repo)),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
        snapshot(repoRoot: canonicalPath(repo), branch: "main"),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(GitActionHandlers.missingStagedChanges())
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )
    let stagedBeforeCommit = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(stagedBeforeCommit)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "ship it",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("   ")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(GitActionHandlers.emptyCommitMessage())
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    let committed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(committed)
    let commitRequests = await mutations.commitRequests()
    XCTAssertEqual(commitRequests.map(\.message), ["ship it"])
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
  }

  func testCommitRefreshesHistoryOnlyWhenHistoryTabIsSelected() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let stagedSnapshot = snapshot(
      repoRoot: repoRoot,
      files: [
        GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
      ]
    )
    let refresher = RecordingGitRefreshService(
      snapshots: [
        stagedSnapshot,
        stagedSnapshot,
        snapshot(repoRoot: repoRoot),
      ]
    )
    let mutations = RecordingGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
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
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    let committed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(committed)

    let slices = await refresher.requestedSlices()
    XCTAssertEqual(
      slices,
      [
        [.branch, .workingTree],
        [.history, .stash],
        [.branch, .workingTree, .history],
      ])
  }

  func testMutationUsesExactReturnedDomainsAndOperationID() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let staged = snapshot(
      repoRoot: repoRoot,
      files: [
        GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
      ])
    let refresher = RecordingGitRefreshService(snapshots: [staged, staged, staged])
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    try focusedGitModel(in: runtime).selectPanelTab(.history)
    var refreshCount = await refresher.requestedSlices().count
    for _ in 0..<200 where refreshCount < 2 {
      try? await Task.sleep(for: .milliseconds(10))
      refreshCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(refreshCount, 2)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    try await mutations.waitForCommitCount(1)
    let commitRequests = await mutations.commitRequests()
    let operationID = try XCTUnwrap(commitRequests.first?.operationID)
    await mutations.completeCommit(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.stash]))
    )
    refreshCount = await refresher.requestedSlices().count
    for _ in 0..<200 where refreshCount < 3 {
      try? await Task.sleep(for: .milliseconds(10))
      refreshCount = await refresher.requestedSlices().count
    }
    XCTAssertEqual(refreshCount, 3)

    let requestedSlices = await refresher.requestedSlices()
    let refreshRequests = await refresher.requests()
    XCTAssertEqual(requestedSlices.last, [.stash])
    XCTAssertEqual(refreshRequests.last?.operationID, operationID)
  }

  func testDuplicateCommitWhilePendingIsRejectedBeforeSecondMutation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
        snapshot(repoRoot: canonicalPath(repo)),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.commit"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A Git commit is already pending.",
          diagnosticCode: "git_commit_pending"
        ))
    )

    try await mutations.waitForCommitCount(1)
    let commitRequests = await mutations.commitRequests()
    XCTAssertEqual(commitRequests.map(\.message), ["ship it"])
    await mutations.completeCommit(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.branch, .status, .history]))
    )
    let committed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == false
    }
    XCTAssertTrue(committed)
  }

  func testCommitWhileRowOperationPendingIsRejectedBeforeCommitMutation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged),
            GitChangedFile(path: "Sources/App.swift", unstagedState: .modified, bucket: .unstaged),
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(repo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged),
            GitChangedFile(path: "Sources/App.swift", stagedState: .modified, bucket: .staged),
          ]
        ),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) },
      gitCommit: { request in try await mutations.commit(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("Sources/App.swift")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    try await mutations.waitForStageCount(1)
    XCTAssertEqual(
      try focusedGitModel(in: runtime).pendingRowOperations["Sources/App.swift"], .stage)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("ship it")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A Git file operation is pending. Wait for it to finish before committing.",
          diagnosticCode: "git_file_operation_pending"
        ))
    )
    let commitRequests = await mutations.commitRequests()
    XCTAssertEqual(commitRequests, [])

    await mutations.completeStage(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.status]))
    )
    let cleared = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(cleared)
  }
}

private enum PendingGitFileOperation: CaseIterable {
  case stage
  case unstage

  var label: String {
    switch self {
    case .stage:
      "duplicate stage"
    case .unstage:
      "duplicate unstage"
    }
  }

  var actionID: ActionID {
    switch self {
    case .stage:
      "git.stage_file"
    case .unstage:
      "git.unstage_file"
    }
  }

  var request: ActionRequest {
    ActionRequest(id: actionID, payload: ["path": .string("README.md")])
  }

  var initialFile: GitChangedFile {
    switch self {
    case .stage:
      GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
    case .unstage:
      GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
    }
  }

  var completedFile: GitChangedFile {
    switch self {
    case .stage:
      GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
    case .unstage:
      GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
    }
  }
}
