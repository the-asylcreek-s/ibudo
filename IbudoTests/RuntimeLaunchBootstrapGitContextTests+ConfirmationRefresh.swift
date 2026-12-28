import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testCancelledGitPanelConfirmationRevokesBothAuthoritiesAndCannotStartGit()
    async throws
  {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let runner = RecordingStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: AlwaysDirtyStashPreflightObserver(),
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
    let request = ActionRequest(
      id: "git.apply_stash",
      payload: ["target_id": .string(target.id)]
    )
    let completion = GitPanelDispatchCompletionProbe()

    let immediate = dispatchGitPanelActionIfAsync(
      request,
      context: context,
      runtime: setup.runtime,
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: setup.runtime.runtimeTraceRecorder
      ),
      confirmAction: { _ in false },
      completion: { completion.record($0) }
    )
    guard case .succeeded = immediate else {
      return XCTFail("Expected immediate async receipt: \(String(describing: immediate))")
    }
    let cancelled = try await completion.wait()
    guard case .requiresConfirmation(let prompt) = cancelled else {
      return XCTFail("Expected cancelled prompt result: \(String(describing: cancelled))")
    }
    XCTAssertEqual(setup.runtime.gitFocusedRepoRuntimeStore.issuedStashConfirmationCount, 0)
    var counts = await service.confirmationAuthorityCounts()
    XCTAssertEqual(counts.issued, 0)
    XCTAssertEqual(counts.consumed, 0)

    await setup.runtime.gitFocusedRepoRuntimeStore.cancelStashConfirmation(prompt.id)
    counts = await service.confirmationAuthorityCounts()
    XCTAssertEqual(counts.issued, 0)
    XCTAssertEqual(counts.consumed, 0)

    let forged = try await setup.runtime.actionDispatcher.dispatchAsync(
      request,
      context: context,
      confirmation: .confirmed(prompt.id)
    )
    guard case .failed(let failure) = forged else {
      return XCTFail("Expected revoked confirmation refusal: \(forged)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_confirmation_required")
    let commandCount = await runner.count
    XCTAssertEqual(commandCount, 0)
  }

  func testConfirmedStashUsesIssuedTargetAfterPresentationRenumberWithoutReprompt()
    async throws
  {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let runner = RecordingStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: RenumberedConfirmationPreflightObserver(),
      objectResolver: FixedStashObjectResolver(objectID: objectID)
    )
    let setup = try await makeCapturedStashRuntime(stashMutationService: service)
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    let request = ActionRequest(
      id: "git.apply_stash",
      payload: ["target_id": .string(target.id)]
    )

    let initial = try await setup.runtime.actionDispatcher.dispatchAsync(
      request,
      context: context
    )
    guard case .requiresConfirmation(let prompt) = initial else {
      return XCTFail("Expected one confirmation prompt: \(initial)")
    }
    let snapshot = try XCTUnwrap(model.state.resolvedContext?.snapshot)
    model.reconcileNativePresentation(
      with: GitRepositorySnapshot(
        repositoryID: snapshot.repositoryID,
        displayName: snapshot.displayName,
        stashes: [
          GitStashEntry(
            ref: "stash@{1}",
            index: 1,
            objectID: objectID,
            subject: "renumbered"
          )
        ],
        availability: snapshot.availability
      )
    )
    XCTAssertNil(model.nativeStashTarget(id: target.id))

    let confirmed = try await setup.runtime.actionDispatcher.dispatchAsync(
      request,
      context: context,
      confirmation: .confirmed(prompt.id)
    )
    guard case .failed(let failure) = confirmed else {
      return XCTFail("Expected final-preflight refusal: \(confirmed)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_confirmation_stale")
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")
    let commandCountAfterRefusal = await runner.count
    XCTAssertEqual(commandCountAfterRefusal, 0)

    let replayed = try await setup.runtime.actionDispatcher.dispatchAsync(
      request,
      context: context,
      confirmation: .confirmed(prompt.id)
    )
    guard case .unavailable(let unavailable) = replayed else {
      return XCTFail("Expected stale replay refusal: \(replayed)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "git_captured_source_stale")
    let commandCountAfterReplay = await runner.count
    XCTAssertEqual(commandCountAfterReplay, 0)
  }

  func testInitialStashSelectorMismatchPublishesRefusalEvidenceAndRefreshesStash()
    async throws
  {
    let traceLines = InMemoryTraceLineSink()
    let runner = RecordingStashCommandRunner()
    let mismatchedObjectID = try GitObjectID(
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    )
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: CleanStashPreflightObserver(),
      objectResolver: FixedStashObjectResolver(objectID: mismatchedObjectID)
    )
    let setup = try await makeCapturedStashRuntime(
      stashMutationService: service,
      lineSink: traceLines.enqueue
    )
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let (notices, bell) = recordingGitNotices()
    notices.isInFront = { true }
    GitRuntimeComposition.notices = notices
    defer { GitRuntimeComposition.notices = nil }
    _ = setup.runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"),
      context: setup.runtime.currentActionContext())
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(context.activePanelMode, .git)
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    let refreshCount = await setup.refreshProbe.count

    let result = try await setup.runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
      context: setup.runtime.currentActionContext()
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected stale selector refusal: \(result)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_selector_stale")
    // The open panel draws this one only in an expanded Stashes section.
    let told = await waitUntilGitContext { bell.items.first?.app == "Couldn't apply stash" }
    XCTAssertTrue(told, "\(bell.items)")
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")
    XCTAssertEqual(
      model.stashInlineNotification?.recovery,
      "The repository changed before Git could start. Review the current changes and try again."
    )
    let refreshed = await setup.refreshProbe.count
    XCTAssertGreaterThan(refreshed, refreshCount)
    let lastRefresh = await setup.refreshProbe.lastRequest()
    XCTAssertEqual(lastRefresh?.slices, [.stash])
    let events = try setup.runtime.activityEventStore.recent(limit: 20).filter {
      $0.draft.actionID == ActionID("git.apply_stash")
    }
    XCTAssertEqual(events.map(\.draft.status), [.failed])
    XCTAssertEqual(events.first?.draft.diagnosticCode, "git_stash_selector_stale")
    let traceOutput = traceLines.lines.joined(separator: "\n")
    XCTAssertEqual(events.first?.draft.context.repoPath, setup.repo.path)
    XCTAssertNotNil(events.first?.draft.metadata["display_name"])
    for forbidden in [setup.repo.path, target.entry.ref, target.entry.objectID.rawValue, target.entry.subject] {
      XCTAssertFalse(traceOutput.contains(forbidden))
    }
    for forbidden in [target.entry.objectID.rawValue, target.entry.subject] {
      XCTAssertFalse(String(describing: events).contains(forbidden))
    }
    let commandCount = await runner.count
    XCTAssertEqual(commandCount, 0)
  }

  func testInitialGenericStashPreflightFailurePublishesGenericEvidenceAndDoesNotStartGit()
    async throws
  {
    let runner = RecordingStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: FailingInitialStashPreflightObserver(),
      objectResolver: FixedStashObjectResolver(
        objectID: try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
      )
    )
    let setup = try await makeCapturedStashRuntime(
      stashMutationService: service
    )
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    let result = try await setup.runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(target.id)]),
      context: setup.runtime.currentActionContext()
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected generic preflight failure: \(result)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_preflight_failed")
    XCTAssertNil(model.stashInlineNotification)
    XCTAssertEqual(model.lastInlineFailure?.message, "Stash was not popped")
    XCTAssertEqual(
      model.lastInlineFailure?.recovery,
      "Review the current repository state and try again."
    )
    let events = try setup.runtime.activityEventStore.recent(limit: 20).filter {
      $0.draft.actionID == ActionID("git.pop_stash")
    }
    XCTAssertEqual(events.map(\.draft.status), [.failed])
    XCTAssertEqual(events.first?.draft.diagnosticCode, "git_stash_preflight_failed")
    let commandCount = await runner.count
    XCTAssertEqual(commandCount, 0)
  }
}

private actor AlwaysDirtyStashPreflightObserver: GitStashPreflightObserving {
  func observe(repoRoot _: String, requestID _: GitRequestID) -> GitStashPreflightObservation {
    GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
      supportState: .supported,
      stateGeneration: 1
    )
  }
}

@MainActor
private final class GitPanelDispatchCompletionProbe {
  private var result: ActionDispatchResult?
  private var recorded = false

  func record(_ result: ActionDispatchResult?) {
    self.result = result
    recorded = true
  }

  func wait(file: StaticString = #filePath, line: UInt = #line) async throws
    -> ActionDispatchResult?
  {
    try await waitForGitTest("dispatch completion", file: file, line: line) { recorded }
    return result
  }
}

private actor RenumberedConfirmationPreflightObserver: GitStashPreflightObserving {
  private var count = 0

  func observe(repoRoot _: String, requestID _: GitRequestID) -> GitStashPreflightObservation {
    count += 1
    return GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged]),
      supportState: .supported,
      stateGeneration: count
    )
  }
}

private struct FailingInitialStashPreflightObserver: GitStashPreflightObserving {
  func observe(repoRoot: String, requestID _: GitRequestID) async throws
    -> GitStashPreflightObservation
  {
    throw GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: "git_stash_preflight_failed",
      retrySuitability: .retryable,
      message: "Stash preflight failed."
    )
  }
}
