import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testSuspendedStashMutationPublishesPendingGitPanelProjectionUntilCompletion()
    async throws
  {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let commandRunner = SuspendedStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: commandRunner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: CleanStashPreflightObserver(),
      objectResolver: FixedStashObjectResolver(objectID: objectID)
    )
    let setup = try await makeCapturedStashRuntime(
      history: [
        GitHistoryEntry(
          objectID: objectID,
          shortHash: "bbbbbbb",
          authorName: "Ada",
          subject: "Keep readable"
        )
      ],
      stashMutationService: service
    )
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let tabID = setup.runtime.workspaceTabStore.selectedTabID
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let runtimeModel = try XCTUnwrap(
      setup.runtime.gitFocusedRepoRuntimeStore.model(for: tabID)
    )
    let target = try XCTUnwrap(runtimeModel.nativeStashTargets.first)
    let pendingInvalidation = GitPanelProjectionInvalidationProbe()
    withObservationTracking {
      _ = runtimeModel.isStashMutationPending
    } onChange: {
      Task { await pendingInvalidation.record() }
    }

    let action = Task { @MainActor in
      try await setup.runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
        context: setup.runtime.currentActionContext()
      )
    }
    try await commandRunner.waitUntilSuspended()
    for _ in 0..<20 {
      if await pendingInvalidation.count > 0 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let pendingInvalidationCount = await pendingInvalidation.count
    XCTAssertEqual(pendingInvalidationCount, 1)

    let pendingProjection = nativeWorkspaceTabGitPanelTransientState(
      tabID: tabID,
      runtime: setup.runtime
    )
    let pendingModel = GitPanelModel(
      state: nativeWorkspaceTabGitPanelState(tabID: tabID, runtime: setup.runtime),
      transient: pendingProjection
    )
    XCTAssertTrue(pendingProjection.isStashOperationPending)
    XCTAssertEqual(pendingModel.stashPendingMessage, "Stash operation in progress…")
    let commitRow = try XCTUnwrap(pendingModel.historyRows.first)
    let stashRow = try XCTUnwrap(pendingModel.stashRows.first)
    XCTAssertNotNil(pendingModel.request(for: commitRow))
    XCTAssertNotNil(pendingModel.request(for: stashRow, actionID: "git.open_stash_diff"))
    for actionID: ActionID in ["git.apply_stash", "git.pop_stash", "git.drop_stash"] {
      XCTAssertNil(pendingModel.request(for: stashRow, actionID: actionID))
    }
    XCTAssertNil(pendingModel.createStashRequest(target: .tracked, message: nil))

    let completionInvalidation = GitPanelProjectionInvalidationProbe()
    withObservationTracking {
      _ = runtimeModel.isStashMutationPending
    } onChange: {
      Task { await completionInvalidation.record() }
    }
    await commandRunner.release()
    _ = try await action.value
    for _ in 0..<20 {
      if await completionInvalidation.count > 0 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let completionInvalidationCount = await completionInvalidation.count
    XCTAssertEqual(completionInvalidationCount, 1)
    XCTAssertFalse(
      nativeWorkspaceTabGitPanelTransientState(
        tabID: tabID,
        runtime: setup.runtime
      ).isStashOperationPending
    )
  }
}

private actor GitPanelProjectionInvalidationProbe {
  private(set) var count = 0

  func record() {
    count += 1
  }
}
