import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testStashMutationHoldsWatcherRefreshUntilAuthoritativeReconciliation() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let repoRoot = canonicalPath(repo)
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "captured",
      stashes: [
        GitStashEntry(
          ref: "stash@{0}",
          index: 0,
          objectID: objectID,
          subject: "captured"
        )
      ],
      availability: GitRepositoryAvailability(state: .available)
    )
    let harness = RuntimeGitRefreshHarness(snapshot: snapshot)
    let runner = FirstStashCommandSuspender()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: OwnershipCleanStashPreflightObserver(),
      objectResolver: OwnershipStashObjectResolver(objectID: objectID)
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, _ in
        try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in await harness.startWatching() },
      gitStashMutationService: service
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let sidebarReady = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(sidebarReady)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history,
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let stashPresented = await waitForPresentedStash(in: runtime)
    XCTAssertTrue(stashPresented)
    let target = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)

    await runner.suspendNextCommand()
    let action = Task { @MainActor in
      try await runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
        context: runtime.currentActionContext()
      )
    }
    try await runner.waitUntilSuspended()
    let acquisitionCount = await harness.acquisitionCount()

    await harness.emit(.stashRefChanged)
    try await Task.sleep(for: .milliseconds(350))
    let acquisitionCountWhileSuspended = await harness.acquisitionCount()
    XCTAssertEqual(acquisitionCountWhileSuspended, acquisitionCount)

    await runner.releaseSuspendedCommand()
    guard case .succeeded = try await action.value else {
      return XCTFail("Expected stash apply to succeed")
    }
    let mutationRefreshCompleted = await harness.waitForAcquisitionCount(acquisitionCount + 1)
    XCTAssertTrue(mutationRefreshCompleted)
    let recordedRequests = await harness.recordedRequests()
    let refresh = try XCTUnwrap(recordedRequests.last)
    XCTAssertEqual(refresh.effect.triggers, [.mutation, .watcher])
    XCTAssertEqual(refresh.effect.operationFamilies, [.stash])
  }

  func testSuccessfulPopAcceptsRefreshThatRemovesOriginatingStash() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let file = repo.appendingPathComponent("tracked.txt")
    try Data("base\n".utf8).write(to: file)
    try runCapturedGit(["add", "tracked.txt"], in: repo)
    try runCapturedGit(
      [
        "-c", "user.name=Ibudo Tests", "-c", "user.email=ibudo@example.test", "commit", "-m",
        "base",
      ],
      in: repo
    )
    try Data("stashed\n".utf8).write(to: file)
    try runCapturedGit(["stash", "push", "-m", "pop-target"], in: repo)
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    let resolved = await waitUntilGitContext(timeout: 30) {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.snapshot?.availability.state == .available
    }
    XCTAssertTrue(resolved)
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history,
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let presented = await waitUntilGitContext(timeout: 30) { model.nativeStashTargets.isEmpty == false }
    XCTAssertTrue(presented)
    let target = try XCTUnwrap(model.nativeStashTargets.first)

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(target.id)]),
      context: runtime.currentActionContext()
    )

    guard case .succeeded = result else {
      return XCTFail("Expected Pop success after authoritative stash removal: \(result)")
    }
    XCTAssertTrue(model.nativeStashTargets.isEmpty)
  }

  func testCancelledStashCommandRecordsCancelledTerminalTrace() async throws {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let traceLines = InMemoryTraceLineSink()
    let service = GitStashMutationService(
      commandRunner: CancelledStashCommandRunner(),
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: CleanStashPreflightObserver(),
      objectResolver: FixedStashObjectResolver(objectID: objectID)
    )
    let setup = try await makeCapturedStashRuntime(
      stashMutationService: service,
      lineSink: traceLines.enqueue
    )
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history,
        context: setup.runtime.currentActionContext()
      ),
      .succeeded
    )
    let target = try XCTUnwrap(try focusedGitModel(in: setup.runtime).nativeStashTargets.first)

    let result = try await setup.runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
      context: setup.runtime.currentActionContext()
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected cancelled stash command: \(result)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_cancelled")
    let terminalTrace = try XCTUnwrap(
      traceLines.lines.last {
        $0.contains("\"name\":\"git.stash.mutation\"")
          && $0.contains("\"result\":\"cancelled\"")
      }
    )
    XCTAssertTrue(terminalTrace.contains("\"status\":\"cancelled\""))
  }

  func testStashInlineFailureAcceptsOnlyCurrentOperationAndNewOperationClearsIt() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let model = try focusedGitModel(in: setup.runtime)
    let older = GitOperationID("older")
    let newer = GitOperationID("newer")

    model.beginStashOperation(older)
    model.publishStashNotification(
      operationID: older,
      actionID: "git.pop_stash",
      diagnosticCode: "older_failure",
      title: "Stash was not popped",
      message: "Older failure"
    )
    XCTAssertNil(model.lastInlineFailure)
    XCTAssertEqual(model.stashInlineNotification?.diagnosticCode, "older_failure")
    model.finishStashOperation(older)
    let refreshCount = await setup.refreshProbe.count
    model.refreshFromUserAction()
    for _ in 0..<100 {
      if await setup.refreshProbe.count > refreshCount { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(model.stashInlineNotification?.diagnosticCode, "older_failure")

    model.beginStashOperation(newer)
    XCTAssertNil(model.lastInlineFailure)
    XCTAssertNil(model.stashInlineNotification)
    model.publishStashFailure(
      operationID: older,
      actionID: "git.pop_stash",
      diagnosticCode: "late_failure",
      title: "Stash was not popped",
      message: "Late failure"
    )
    XCTAssertNil(model.lastInlineFailure)
    model.publishStashFailure(
      operationID: newer,
      actionID: "git.drop_stash",
      diagnosticCode: "current_failure",
      title: "Stash was not dropped",
      message: "Current failure"
    )
    XCTAssertEqual(model.lastInlineFailure?.diagnosticCode, "current_failure")
  }

  func testStashNotificationSurvivesUnrelatedMutationsAndClearsOnTabReset() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let model = try focusedGitModel(in: setup.runtime)
    let context = try XCTUnwrap(model.state.resolvedContext)
    let operationID = GitOperationID("stash-notification")
    model.beginStashOperation(operationID)
    model.publishStashNotification(
      operationID: operationID,
      actionID: "git.drop_stash",
      diagnosticCode: "git_stash_confirmation_required",
      title: "Stash was not dropped",
      message:
        "The repository changed before Git could start. Review the current changes and try again."
    )
    model.finishStashOperation(operationID)

    let mutations: [GitFocusedRepoMutation] = [
      .bulk(
        GitFocusedRepoBulkMutation(
          context: context,
          operation: .stage,
          operationID: GitOperationID("stage"),
          requestID: GitRequestID("stage")
        )),
      .bulk(
        GitFocusedRepoBulkMutation(
          context: context,
          operation: .unstage,
          operationID: GitOperationID("unstage"),
          requestID: GitRequestID("unstage")
        )),
      .commit(
        GitFocusedRepoCommitMutation(
          context: context,
          message: "Commit",
          operationID: GitOperationID("commit"),
          requestID: GitRequestID("commit")
        )),
    ]
    for mutation in mutations {
      model.publishMutationRequested(mutation)
      XCTAssertNil(model.lastInlineFailure)
      XCTAssertEqual(
        model.stashInlineNotification?.diagnosticCode,
        "git_stash_confirmation_required"
      )
    }

    let firstTabID = setup.runtime.workspaceTabStore.selectedTabID
    guard case .created = setup.runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected second tab")
    }
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectTab(firstTabID),
      .selected(firstTabID)
    )
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertNil(model.stashInlineNotification)
  }

  func testStashOwnershipExcludesSameRepositoryAcrossTabsAndAllowsIndependentRepository()
    async throws
  {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let refresh = MultiRepositoryStashRefresh(objectID: objectID)
    let runner = FirstStashCommandSuspender()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: OwnershipCleanStashPreflightObserver(),
      objectResolver: OwnershipStashObjectResolver(objectID: objectID)
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRepo.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await refresh.refresh(request, repositoryStore: store)
      },
      gitStashMutationService: service
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let resolved = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.snapshot?.availability.state == .available
    }
    XCTAssertTrue(resolved)
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history, context: runtime.currentActionContext()),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    var presented = await waitForPresentedStash(in: runtime)
    XCTAssertTrue(presented)
    let firstTabID = runtime.workspaceTabStore.selectedTabID
    let firstTarget = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)
    await runner.suspendNextCommand()
    let firstAction = Task { @MainActor in
      try await runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(firstTarget.id)]),
        context: runtime.currentActionContext()
      )
    }
    try await runner.waitUntilSuspended()

    guard case .created(let secondTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected second tab")
    }
    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history, context: runtime.currentActionContext()),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    presented = await waitForPresentedStash(in: runtime)
    XCTAssertTrue(presented)
    let sameRepoTarget = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)
    XCTAssertTrue(
      nativeWorkspaceTabGitPanelTransientState(tabID: firstTabID, runtime: runtime)
        .isStashOperationPending
    )
    XCTAssertTrue(
      nativeWorkspaceTabGitPanelTransientState(tabID: secondTabID, runtime: runtime)
        .isStashOperationPending
    )
    let excluded = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(sameRepoTarget.id)]),
      context: runtime.currentActionContext()
    )
    guard case .unavailable(let unavailable) = excluded else {
      return XCTFail("Expected repository-wide exclusion: \(excluded)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "git_stash_operation_pending")

    try replaceSelectedPane(
      in: runtime,
      withKind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: secondRepo.path)
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history, context: runtime.currentActionContext()),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    presented = await waitForPresentedStash(in: runtime)
    XCTAssertTrue(presented)
    XCTAssertFalse(
      nativeWorkspaceTabGitPanelTransientState(tabID: secondTabID, runtime: runtime)
        .isStashOperationPending
    )
    let independentTarget = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)
    let independent = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(independentTarget.id)]),
      context: runtime.currentActionContext()
    )
    guard case .succeeded = independent else {
      return XCTFail("Expected independent repository operation: \(independent)")
    }

    await runner.releaseSuspendedCommand()
    _ = try await firstAction.value
    XCTAssertEqual(runtime.workspaceTabStore.selectTab(firstTabID), .selected(firstTabID))
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .history, context: runtime.currentActionContext()),
      .succeeded
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    presented = await waitForPresentedStash(in: runtime)
    XCTAssertTrue(presented)
    let releasedTarget = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)
    let released = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(releasedTarget.id)]),
      context: runtime.currentActionContext()
    )
    guard case .succeeded = released else {
      return XCTFail("Expected ownership release: \(released)")
    }
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, firstTabID)
    XCTAssertNotEqual(firstTabID, secondTabID)
  }

  private func waitForPresentedStash(in runtime: IbudoRuntime) async -> Bool {
    await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .nativeStashTargets.isEmpty == false
    }
  }
}

private actor MultiRepositoryStashRefresh {
  let objectID: GitObjectID

  init(objectID: GitObjectID) {
    self.objectID = objectID
  }

  func refresh(
    _ request: GitCoalescedRefreshRequest,
    repositoryStore: GitRepositoryStore
  ) async -> GitRepositoryRefreshOutcome? {
    let repositoryID = request.acquisition.repositoryID
    let snapshot = GitRepositorySnapshot(
      repositoryID: repositoryID,
      displayName: "captured",
      stashes: [
        GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "captured")
      ],
      availability: GitRepositoryAvailability(state: .available)
    )
    let storeRequest = await repositoryStore.beginRefresh(
      repoRoot: repositoryID.root,
      slices: request.requestedSlices
    )
    return await repositoryStore.completeRefresh(
      request: storeRequest,
      result: .success(snapshot),
      slices: request.requestedSlices,
      ownershipLease: request.ownershipLease
    )
  }
}

private actor FirstStashCommandSuspender: GitCommandRunning {
  private var shouldSuspend = false
  private var suspended = false
  private var suspendedWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func suspendNextCommand() {
    shouldSuspend = true
  }

  func run(_: GitCommandRequest) async -> GitCommandResult {
    if shouldSuspend {
      shouldSuspend = false
      suspended = true
      suspendedWaiters.forEach { $0.resume() }
      suspendedWaiters = []
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    return GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      commandSummary: "git stash"
    )
  }

  func waitUntilSuspended() async throws {
    if suspended { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.awaitSuspension() }
      group.addTask {
        try await Task.sleep(for: .seconds(2))
        throw NSError(domain: "FirstStashCommandSuspender", code: 1)
      }
      _ = try await group.next()
      group.cancelAll()
    }
  }

  private func awaitSuspension() async {
    if suspended { return }
    await withCheckedContinuation { suspendedWaiters.append($0) }
  }

  func releaseSuspendedCommand() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}

private struct OwnershipCleanStashPreflightObserver: GitStashPreflightObserving {
  func observe(repoRoot _: String, requestID _: GitRequestID) async throws
    -> GitStashPreflightObservation
  {
    GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(),
      supportState: .supported,
      stateGeneration: 1
    )
  }
}

private struct OwnershipStashObjectResolver: GitStashObjectResolving {
  let objectID: GitObjectID

  func resolve(repoRoot _: String, selector _: String, requestID _: GitRequestID) async throws
    -> GitObjectID
  {
    objectID
  }
}

struct CleanStashPreflightObserver: GitStashPreflightObserving {
  func observe(repoRoot _: String, requestID _: GitRequestID) async throws
    -> GitStashPreflightObservation
  {
    GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(),
      supportState: .supported,
      stateGeneration: 1
    )
  }
}

actor RecordingStashCommandRunner: GitCommandRunning {
  private(set) var count = 0

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    count += 1
    return GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      commandSummary: "git stash"
    )
  }
}

struct CancelledStashCommandRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 1,
      commandSummary: "git stash",
      cancelled: true
    )
  }
}

actor SuspendedStashCommandRunner: GitCommandRunning {
  private(set) var count = 0
  private var suspended = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var continuation: CheckedContinuation<Void, Never>?

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    count += 1
    suspended = true
    waiters.forEach { $0.resume() }
    waiters = []
    await withCheckedContinuation { continuation = $0 }
    return GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      commandSummary: "git stash"
    )
  }

  func waitUntilSuspended() async throws {
    if suspended { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.awaitSuspension() }
      group.addTask {
        try await Task.sleep(for: .seconds(2))
        throw NSError(domain: "SuspendedStashCommandRunner", code: 1)
      }
      _ = try await group.next()
      group.cancelAll()
    }
  }

  private func awaitSuspension() async {
    if suspended { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}

struct FixedStashObjectResolver: GitStashObjectResolving {
  let objectID: GitObjectID

  func resolve(repoRoot _: String, selector _: String, requestID _: GitRequestID) async throws
    -> GitObjectID
  {
    objectID
  }
}

func runCapturedGit(_ arguments: [String], in directory: URL) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git"] + arguments
  process.currentDirectoryURL = directory
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    throw NSError(
      domain: "RuntimeLaunchBootstrapGitContextTests",
      code: Int(process.terminationStatus),
      userInfo: [NSLocalizedDescriptionKey: message]
    )
  }
}
