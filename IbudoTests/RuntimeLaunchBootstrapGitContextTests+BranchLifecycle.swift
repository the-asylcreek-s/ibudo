import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
final class RuntimeLaunchBootstrapGitBranchLifecycleTests: RuntimeLaunchBootstrapGitContextTestCase {
  func testBranchSheetSurvivesReportedDirectoryBecomingRequestedAtSamePath() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let subdirectory = repo.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
    let store = GitFocusedRepoRuntimeStore(
      repositoryRefreshService: GitRepositoryRefreshService(repositoryStore: GitRepositoryStore()),
      repositoryMutationService: GitRepositoryMutationService(operationQueue: GitOperationQueue()),
      traceRecorder: nil
    )
    func actionContext(_ path: String, source: TerminalContextCWDSource) -> ActionContextSnapshot {
      ActionContextSnapshot(
        workspace: WorkspaceActionContext(id: "workspace", index: 0, name: "Workspace"),
        workspaceTab: WorkspaceTabContext(id: "tab", index: 0, title: "Tab"),
        selectedPane: PaneActionContext(id: "pane", index: 0, kind: .terminal, title: "zsh"),
        lastTerminalLikePane: TerminalLikeActionContext(
          id: "pane",
          resolvedTerminalContext: ResolvedTerminalContextSnapshot(
            workspaceID: "workspace", workspaceTabID: "tab", paneContentID: "pane",
            paneKind: .terminal, resolvedAt: Date(), localCWD: path,
            providerResourceGeneration: 1, cwdSource: source
          )
        )
      )
    }

    var reported = actionContext(repo.path, source: .shellReported)
    _ = await store.reconcileSelectedTab(context: reported, liveTabIDs: ["tab"])
    let model = try XCTUnwrap(store.model(for: "tab"))
    defer { model.close() }
    let resolved = try XCTUnwrap(model.state.resolvedContext)
    reported.repo = RepoActionContext(
      root: resolved.repoRoot, contextGeneration: resolved.contextGeneration)
    model.presentBranchWorkflow(
      .rename(GitCurrentBranchTarget(
        repositoryID: resolved.repositoryID, fullRefName: "refs/heads/main")),
      capturedContext: reported
    )
    let presentation = try XCTUnwrap(model.branchPresentation)

    _ = NSApplication.shared
    GitBranchInputModalCoordinator.beginSheetForTesting = nil
    GitBranchInputModalCoordinator.endSheetForTesting = nil
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    defer { parent.orderOut(nil) }
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      restoreFocus: { _ in },
      isValid: { store.actionContext($0.context, matches: model) }
    )
    let sheet = Task {
      await coordinator.present(
        GitBranchInputModalRequest(presentation: presentation, origin: .panel),
        parentWindow: parent)
    }
    defer { coordinator.shutdown() }
    let opened = await waitUntilGitContext { parent.attachedSheet != nil }
    guard opened else { return XCTFail("Expected the branch sheet to attach") }
    coordinator.inputForTesting?.stringValue = "typed-branch"

    var requested = actionContext(repo.path, source: .requested)
    let reportedTarget = try XCTUnwrap(
      store.target(from: reported, workspaceID: "workspace", workspaceTabID: "tab"))
    let requestedTarget = try XCTUnwrap(
      store.target(from: requested, workspaceID: "workspace", workspaceTabID: "tab"))
    XCTAssertTrue(reportedTarget.hasSameRetargetIdentity(as: requestedTarget))
    let didRetarget = await store.reconcileSelectedTab(context: requested, liveTabIDs: ["tab"])
    XCTAssertFalse(didRetarget)
    requested.repo = reported.repo
    XCTAssertTrue(store.actionContext(requested, matches: model))
    coordinator.invalidateIfNeeded()
    XCTAssertNotNil(parent.attachedSheet)
    XCTAssertEqual(coordinator.inputForTesting?.stringValue, "typed-branch")
    XCTAssertEqual(model.branchPresentation, presentation)

    let moved = actionContext(subdirectory.path, source: .requested)
    let movedTarget = try XCTUnwrap(
      store.target(from: moved, workspaceID: "workspace", workspaceTabID: "tab"))
    XCTAssertFalse(requestedTarget.hasSameRetargetIdentity(as: movedTarget))
    let didMove = await store.reconcileSelectedTab(context: moved, liveTabIDs: ["tab"])
    guard didMove else { return XCTFail("Expected a real directory change to retarget") }
    coordinator.invalidateIfNeeded()
    let outcome = await sheet.value
    XCTAssertEqual(outcome, .invalidated)
    XCTAssertNil(parent.attachedSheet)
  }

  func testABranchSheetClosedDuringItsActionLeavesTheFailureToTheBell() async {
    var isValid = true
    var sheetShowsFailure: [Bool] = []
    let coordinator = GitBranchInputModalCoordinator(
      dispatch: { request, _ in
        sheetShowsFailure.append(GitBellRun.sheetShowsFailure())
        isValid = false
        sheetShowsFailure.append(GitBellRun.sheetShowsFailure())
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      restoreFocus: { _ in },
      isValid: { _ in isValid }
    )
    var sheetDidEnd: (@MainActor () -> Void)?
    GitBranchInputModalCoordinator.beginSheetForTesting = { _, _, didEnd in sheetDidEnd = didEnd }
    GitBranchInputModalCoordinator.endSheetForTesting = { _, _ in sheetDidEnd?() }
    defer {
      GitBranchInputModalCoordinator.beginSheetForTesting = nil
      GitBranchInputModalCoordinator.endSheetForTesting = nil
    }
    _ = NSApplication.shared
    let sheet = Task {
      await coordinator.present(
        GitBranchInputModalRequest(
          workflow: .rename(
            repositoryID: GitRepositoryID(root: "/repo"), currentFullRefName: "refs/heads/main",
            proposedName: "topic"),
          context: ActionContextSnapshot(focusedWindowID: "window-1"), origin: .panel),
        parentWindow: NSWindow())
    }
    let opened = await waitUntilGitContext { coordinator.inputForTesting != nil }
    XCTAssertTrue(opened)
    coordinator.submitForTesting()
    let outcome = await sheet.value
    XCTAssertEqual(outcome, .invalidated)
    XCTAssertEqual(sheetShowsFailure, [true, false])
  }

  func testRunningBranchMutationSurvivesRemovedTabAndCompletesThroughReplacementModel()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runner = SuspendedBranchMutationRunner()
    let mutationService = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryMutationService: mutationService
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let originalTabID = runtime.workspaceTabStore.selectedTabID
    let originalModel = try focusedGitModel(in: runtime)
    let repositoryID = try resolvedContext(in: runtime).repositoryID
    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)

    let dispatch = Task { @MainActor in
      try await runtime.actionDispatcher.dispatchAsync(
        createBranchRequest(repositoryID: repositoryID, name: "replacement-race"),
        context: runtime.currentActionContext()
      )
    }
    try await runner.waitUntilSuspended()
    XCTAssertTrue(coordinator.isPending(repositoryID))

    guard case .created(let replacementTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected a replacement tab")
    }
    XCTAssertEqual(
      runtime.workspaceTabStore.closeTab(originalTabID),
      .closed(selectedTabID: replacementTabID)
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let reprojected = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: originalTabID) == nil
        && runtime.gitFocusedRepoRuntimeStore.model(for: replacementTabID)?
          .state.resolvedContext?.repositoryID == repositoryID
        && runtime.gitFocusedRepoRuntimeStore.model(for: replacementTabID)?
          .isBranchMutationPending == true
    }
    let replacementModel = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: replacementTabID)
    )

    XCTAssertTrue(reprojected)
    XCTAssertFalse(originalModel === replacementModel)
    XCTAssertFalse(originalModel.isBranchMutationPending)
    await runner.release()
    let dispatchResult = try await dispatch.value

    XCTAssertEqual(
      dispatchResult,
      .succeeded(ActionDispatchReceipt(actionID: "git.create_branch"))
    )
    XCTAssertFalse(coordinator.isPending(repositoryID))
    XCTAssertFalse(replacementModel.isBranchMutationPending)
  }

  func testApplicationTerminationWaitsForRunningBranchMutationTerminalOutcome() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runner = SuspendedBranchMutationRunner()
    let mutationService = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryMutationService: mutationService
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let repositoryID = try resolvedContext(in: runtime).repositoryID
    let coordinator = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator)
    let terminationCompleted = BranchTerminationCompletion()

    let dispatch = Task { @MainActor in
      try await runtime.actionDispatcher.dispatchAsync(
        createBranchRequest(repositoryID: repositoryID, name: "shutdown-race"),
        context: runtime.currentActionContext()
      )
    }
    try await runner.waitUntilSuspended()
    let termination = runtime.applicationWillTerminate()
    let observeTermination = Task {
      await termination.value
      await terminationCompleted.complete()
    }
    await Task.yield()
    let completedBeforeRelease = await terminationCompleted.current()

    XCTAssertTrue(coordinator.isPending(repositoryID))
    XCTAssertFalse(completedBeforeRelease)
    await runner.release()
    let dispatchResult = try await dispatch.value
    XCTAssertEqual(
      dispatchResult,
      .succeeded(ActionDispatchReceipt(actionID: "git.create_branch"))
    )
    await observeTermination.value
    let completedAfterRelease = await terminationCompleted.current()

    XCTAssertTrue(completedAfterRelease)
    XCTAssertFalse(coordinator.isPending(repositoryID))
  }

  func testSwitchFallsBackWhenCoordinatedReconciliationIsRejected() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    try prepareBranchLifecycleRepository(in: repo)
    let repoRoot = canonicalPath(repo)
    let harness = RuntimeGitRefreshHarness(
      snapshot: branchLifecycleSnapshot(repoRoot: repoRoot, currentName: "main")
    )
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    // The refresh before the toggle already made count 1. The sidebar demand's own catch-up is the
    // first acquisition that asks for history, and an armed failure must not reach it first.
    let sidebarDemandRequested = await harness.waitForRequestedSlice(.history)
    XCTAssertTrue(sidebarDemandRequested)
    let sidebarDemandSettled = await harness.waitForIdle()
    XCTAssertTrue(sidebarDemandSettled)
    let model = try focusedGitModel(in: runtime)
    let initialAcceptance = await model.requestCoordinatedRefresh(
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.branch, .workingTree],
        triggers: [.context],
        requestCount: 1
      )
    )
    XCTAssertTrue(initialAcceptance.accepted)
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.branch.currentName, "main")
    await harness.setSnapshot(
      branchLifecycleSnapshot(repoRoot: repoRoot, currentName: "topic")
    )
    await harness.failNextAcquisition()

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "git.switch_branch",
        payload: [
          "repository_id": .string(repoRoot),
          "full_ref_name": .string("refs/heads/topic"),
        ]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "git.switch_branch"))
    )
    XCTAssertEqual(model.state.resolvedContext?.snapshot?.branch.currentName, "topic")
    XCTAssertNil(model.branchInlineNotification)
    let operationRequests = await harness.recordedRequests().filter {
      $0.effect.operationIDs.isEmpty == false
    }
    XCTAssertEqual(operationRequests.count, 2)
    XCTAssertEqual(
      operationRequests.first?.effect.operationIDs,
      operationRequests.last?.effect.operationIDs
    )
  }

  private func createBranchRequest(
    repositoryID: GitRepositoryID,
    name: String
  ) -> ActionRequest {
    ActionRequest(
      id: "git.create_branch",
      payload: [
        "repository_id": .string(repositoryID.root),
        "name": .string(name),
      ]
    )
  }
}

private actor BranchTerminationCompletion {
  private(set) var value = false

  func complete() {
    value = true
  }

  func current() -> Bool {
    value
  }
}

private func prepareBranchLifecycleRepository(in repository: URL) throws {
  for arguments in [
    [
      "-c", "user.name=Ibudo Tests",
      "-c", "user.email=ibudo-tests@example.invalid",
      "commit", "--allow-empty", "--message", "initial",
    ],
    ["branch", "topic"],
  ] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git"] + arguments
    process.currentDirectoryURL = repository
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let output =
        String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
      throw NSError(
        domain: "BranchLifecycleTests",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: output]
      )
    }
  }
}

private func branchLifecycleSnapshot(
  repoRoot: String,
  currentName: String
) -> GitRepositorySnapshot {
  GitRepositorySnapshot(
    repositoryID: GitRepositoryID(root: repoRoot),
    displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
    branch: GitBranchSnapshot(currentName: currentName),
    branches: [
      GitBranchEntry(
        fullRefName: "refs/heads/main",
        displayName: "main",
        kind: .local,
        objectID: try! GitObjectID(String(repeating: "1", count: 40)),
        isCurrent: currentName == "main"
      ),
      GitBranchEntry(
        fullRefName: "refs/heads/topic",
        displayName: "topic",
        kind: .local,
        objectID: try! GitObjectID(String(repeating: "2", count: 40)),
        isCurrent: currentName == "topic"
      ),
    ],
    workingTree: GitWorkingTreeSnapshot(statusBuckets: [], changedFiles: []),
    availability: GitRepositoryAvailability(state: .available)
  )
}

private actor SuspendedBranchMutationRunner: GitCommandRunning {
  private let runner = GitProcessCommandRunner()
  private var isSuspended = false
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.first == "switch" || request.arguments.first == "branch" {
      isSuspended = true
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    return await runner.run(request)
  }

  func waitUntilSuspended(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("branch mutation to suspend", file: file, line: line) { isSuspended }
  }

  func release() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}
