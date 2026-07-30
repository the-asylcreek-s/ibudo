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
