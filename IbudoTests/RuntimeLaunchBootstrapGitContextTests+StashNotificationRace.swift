import IbudoCommands
import IbudoCore
import IbudoServices
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testLeavingFollowedTabDuringInitialStashPreflightRefusesBeforePromptOrGit()
    async throws
  {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let observer = SuspendedInitialStashPreflightObserver()
    let runner = RecordingStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: observer,
      objectResolver: FixedStashObjectResolver(objectID: objectID)
    )
    let setup = try await makeCapturedStashRuntime(stashMutationService: service)
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let target = try XCTUnwrap(try focusedGitModel(in: setup.runtime).nativeStashTargets.first)
    let action = Task { @MainActor in
      try await setup.runtime.actionDispatcher.dispatchAsync(
        ActionRequest(
          id: "git.apply_stash",
          payload: ["target_id": .string(target.id)]
        ),
        context: context
      )
    }
    try await observer.waitUntilSuspended()

    guard case .created = setup.runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected second tab")
    }
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    await observer.release()

    guard case .failed(let failure) = try await action.value else {
      return XCTFail("Expected followed-repository refusal")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_authorization_stale")
    XCTAssertEqual(setup.runtime.gitFocusedRepoRuntimeStore.issuedStashConfirmationCount, 0)
    let confirmationCounts = await service.confirmationAuthorityCounts()
    XCTAssertEqual(confirmationCounts.issued, 0)
    let commandCount = await runner.count
    XCTAssertEqual(commandCount, 0)
  }

  func testLeavingFollowedTabInvalidatesLateStashNotificationPublication() async throws {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let observer = SuspendedLateNotificationPreflightObserver()
    let runner = RecordingStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: observer,
      objectResolver: FixedStashObjectResolver(objectID: objectID)
    )
    let setup = try await makeCapturedStashRuntime(stashMutationService: service)
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let firstTabID = setup.runtime.workspaceTabStore.selectedTabID
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    let action = Task { @MainActor in
      try await setup.runtime.actionDispatcher.dispatchAsync(
        ActionRequest(
          id: "git.apply_stash",
          payload: ["target_id": .string(target.id)]
        ),
        context: setup.runtime.currentActionContext()
      )
    }
    try await observer.waitUntilSuspended()

    guard case .created = setup.runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected second tab")
    }
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    await observer.release()
    _ = try await action.value
    XCTAssertNil(model.stashInlineNotification)

    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectTab(firstTabID),
      .selected(firstTabID)
    )
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertNil(model.stashInlineNotification)
    let commandCount = await runner.count
    XCTAssertEqual(commandCount, 0)
  }

  func testStashNotificationPublicationImmediatelyInvalidatesPresentation() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let model = try focusedGitModel(in: setup.runtime)
    let operationID = GitOperationID("visible-notification")
    model.beginStashOperation(operationID)
    let invalidation = StashNotificationInvalidationProbe()
    withObservationTracking {
      _ = model.stashInlineNotification
    } onChange: {
      Task { await invalidation.record() }
    }

    model.publishStashNotification(
      operationID: operationID,
      actionID: "git.apply_stash",
      diagnosticCode: "git_stash_confirmation_stale",
      title: "Stash was not applied",
      message: "Review and try again."
    )
    for _ in 0..<20 {
      if await invalidation.count > 0 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")
    let invalidationCount = await invalidation.count
    XCTAssertEqual(invalidationCount, 1)
  }
}

private actor SuspendedInitialStashPreflightObserver: GitStashPreflightObserving {
  private var suspended = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func observe(repoRoot _: String, requestID _: GitRequestID) async
    -> GitStashPreflightObservation
  {
    if !suspended {
      suspended = true
      waiters.forEach { $0.resume() }
      waiters = []
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    return GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
      supportState: .supported,
      stateGeneration: 1
    )
  }

  func waitUntilSuspended() async throws {
    if suspended { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.awaitSuspension() }
      group.addTask {
        try await Task.sleep(for: .seconds(10))
        throw SuspendedInitialPreflightWaitError.timedOut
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
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}

private enum SuspendedInitialPreflightWaitError: Error {
  case timedOut
}

private actor SuspendedLateNotificationPreflightObserver: GitStashPreflightObserving {
  private var count = 0
  private var suspended = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func observe(repoRoot _: String, requestID _: GitRequestID) async
    -> GitStashPreflightObservation
  {
    count += 1
    if count == 3 {
      suspended = true
      waiters.forEach { $0.resume() }
      waiters = []
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    return GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(
        statusBuckets: count >= 3 ? [.unstaged] : []
      ),
      supportState: .supported,
      stateGeneration: count >= 3 ? 2 : 1
    )
  }

  func waitUntilSuspended() async throws {
    if suspended { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func release() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}

private actor StashNotificationInvalidationProbe {
  private(set) var count = 0

  func record() {
    count += 1
  }
}
