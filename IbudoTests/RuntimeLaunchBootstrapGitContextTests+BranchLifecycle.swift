import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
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
    await runner.waitUntilSuspended()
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
    await runner.waitUntilSuspended()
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
    let sidebarDemandReady = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(sidebarDemandReady)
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
  private var suspensionWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.first == "switch" || request.arguments.first == "branch" {
      isSuspended = true
      suspensionWaiters.forEach { $0.resume() }
      suspensionWaiters.removeAll()
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    return await runner.run(request)
  }

  func waitUntilSuspended() async {
    if isSuspended { return }
    await withCheckedContinuation { suspensionWaiters.append($0) }
  }

  func release() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}
