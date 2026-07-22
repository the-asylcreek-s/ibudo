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
        hasStagedChanges: true
      )
    )
    let requests = await refresher.requests()
    XCTAssertEqual(requests.map(\.repoRoot), [canonicalPath(repo)])
    XCTAssertEqual(requests.first?.workspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(requests.first?.workspaceTabID, runtime.workspaceTabStore.selectedTabID)
    XCTAssertEqual(requests.first?.paneContentID, "pane-1")
    XCTAssertEqual(requests.first?.panelMode, PanelModeID.git.rawValue)
    let requestedSlices = await refresher.requestedSlices()
    XCTAssertEqual(requestedSlices, [[.workingTree]])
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
        guard GitRepositoryPath.canonicalRoot(root) == repoRoot else {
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
    await refresher.waitForRequestCount(1)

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
    await resolver.waitForDeferredRequest()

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
    XCTAssertEqual(slices[0], [.workingTree])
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

    model.selectPanelTab(.changes)

    await fulfillment(of: [invalidated], timeout: 1)
    XCTAssertEqual(model.selectedPanelTab, .changes)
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
    await refresher.waitForRequestCount(1)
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
    await refresher.waitForRequestCount(1)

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

  func waitForDeferredRequest() async {
    while deferredContinuation == nil {
      await Task.yield()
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

  func waitForRequestCount(_ count: Int) async {
    while pending.count < count {
      await Task.yield()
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
