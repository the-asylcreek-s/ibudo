import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testCleanApplyChangedAtFinalPreflightPublishesPersistentNotificationAndRequiresReinvoke()
    async throws
  {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let observer = ChangedFinalStashPreflightObserver()
    let commandRunner = RecordingStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: commandRunner,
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
    let refreshCount = await setup.refreshProbe.count

    let dispatch = Task { @MainActor in
      try await setup.runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
        context: setup.runtime.currentActionContext()
      )
    }
    try await observer.waitForFinalPreflight()
    await observer.releaseFinalPreflight()
    let result = try await dispatch.value

    guard case .failed(let failure) = result else {
      return XCTFail("Expected final-preflight refusal without a second prompt: \(result)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_confirmation_required")
    let commandCountAfterRefusal = await commandRunner.count
    XCTAssertEqual(commandCountAfterRefusal, 0)
    let model = try focusedGitModel(in: setup.runtime)
    XCTAssertNil(model.lastInlineFailure)
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")
    XCTAssertEqual(
      model.stashInlineNotification?.recovery,
      "The repository changed before Git could start. Review the current changes and try again."
    )
    let refusalEvents = try setup.runtime.activityEventStore.recent(limit: 20).filter {
      $0.draft.actionID == ActionID("git.apply_stash")
    }
    XCTAssertEqual(refusalEvents.count, 1)
    XCTAssertEqual(refusalEvents.first?.draft.diagnosticCode, "git_stash_confirmation_required")
    let revalidatedRefreshCount = await setup.refreshProbe.count
    XCTAssertGreaterThan(revalidatedRefreshCount, refreshCount)
    _ = await model.revalidateNativeSlices([.workingTree, .stash], trigger: .mutation)
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")
    model.refreshFromUserAction()
    for _ in 0..<100 {
      if await setup.refreshProbe.count > revalidatedRefreshCount { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let manualRefreshCount = await setup.refreshProbe.count
    XCTAssertGreaterThan(manualRefreshCount, revalidatedRefreshCount)
    XCTAssertNil(model.lastInlineFailure)
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")

    await setup.refreshProbe.failNextRefresh(with: refreshFailedError())
    model.refreshFromUserAction()
    for _ in 0..<100 {
      if model.lastInlineFailure?.actionID == "git.refresh" { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(model.lastInlineFailure?.actionID, "git.refresh")
    XCTAssertEqual(model.stashInlineNotification?.message, "Stash was not applied")

    let currentTarget = try XCTUnwrap(model.nativeStashTargets.first)
    let reinvoked = try await setup.runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(currentTarget.id)]),
      context: setup.runtime.currentActionContext()
    )
    guard case .requiresConfirmation(let prompt) = reinvoked else {
      return XCTFail("Expected a fresh dirty Apply prompt: \(reinvoked)")
    }
    XCTAssertTrue(prompt.title.contains("Apply"))
    XCTAssertNil(model.lastInlineFailure)
    XCTAssertNil(model.stashInlineNotification)
    let commandCountAfterReinvoke = await commandRunner.count
    XCTAssertEqual(commandCountAfterReinvoke, 0)
  }

  func testCommandStartedPopAndDropRejectFailedStaleAndCancelledRefreshes() async throws {
    let cases: [(actionID: ActionID, errorCode: GitErrorCode, diagnosticCode: String)] = [
      ("git.pop_stash", .commandFailed, "refresh_failed"),
      ("git.drop_stash", .staleResult, "refresh_stale"),
      ("git.pop_stash", .cancelled, "refresh_cancelled"),
    ]

    for testCase in cases {
      let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
      let commandRunner = RecordingStashCommandRunner()
      let service = GitStashMutationService(
        commandRunner: commandRunner,
        operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
        preflightObserver: CleanStashPreflightObserver(),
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
        id: testCase.actionID,
        payload: ["target_id": .string(target.id)]
      )
      let refreshError = GitContractError(
        code: testCase.errorCode,
        operationFamily: .refresh,
        diagnosticCode: testCase.diagnosticCode,
        retrySuitability: .retryable,
        message: "Refresh was not accepted."
      )

      let result: ActionDispatchResult
      if testCase.actionID == "git.drop_stash" {
        let initial = try await setup.runtime.actionDispatcher.dispatchAsync(
          request,
          context: setup.runtime.currentActionContext()
        )
        guard case .requiresConfirmation(let prompt) = initial else {
          return XCTFail("Expected Drop confirmation: \(initial)")
        }
        await setup.refreshProbe.failNextRefresh(with: refreshError)
        result = try await setup.runtime.actionDispatcher.dispatchAsync(
          request,
          context: setup.runtime.currentActionContext(),
          confirmation: .confirmed(prompt.id)
        )
      } else {
        await setup.refreshProbe.failNextRefresh(with: refreshError)
        result = try await setup.runtime.actionDispatcher.dispatchAsync(
          request,
          context: setup.runtime.currentActionContext()
        )
      }

      guard case .failed(let failure) = result else {
        return XCTFail("Expected rejected refresh after \(testCase.actionID): \(result)")
      }
      XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_refresh_not_accepted")
      XCTAssertEqual(model.lastInlineFailure?.diagnosticCode, "git_refresh_not_accepted")
      XCTAssertFalse(model.nativeStashTargets.isEmpty)
      XCTAssertFalse(model.mutationCoordinator.isStashMutationPending)
      let commandCount = await commandRunner.count
      XCTAssertEqual(commandCount, 1)
      let recordedRefresh = await setup.refreshProbe.lastRequest()
      let lastRefresh = try XCTUnwrap(recordedRefresh)
      XCTAssertEqual(lastRefresh.slices, [.branch, .workingTree, .stash])
    }
  }

  func testCommandStartedStashRefreshesConsumersBeforeOriginPresentationSupersedes()
    async throws
  {
    let repo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: repo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let repoRoot = canonicalPath(repo)
    let secondRepoRoot = canonicalPath(secondRepo)
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "captured",
      stashes: [
        GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "captured")
      ],
      availability: GitRepositoryAvailability(state: .available)
    )
    let secondSnapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: secondRepoRoot),
      displayName: "second",
      availability: GitRepositoryAvailability(state: .available)
    )
    let refresh = SuspendedMutationCoordinatedRefresh(
      snapshots: [
        snapshot.repositoryID: snapshot,
        secondSnapshot.repositoryID: secondSnapshot,
      ]
    )
    let traceLines = InMemoryTraceLineSink()
    let commandRunner = SuspendedStashCommandRunner()
    let service = GitStashMutationService(
      commandRunner: commandRunner,
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      preflightObserver: CleanStashPreflightObserver(),
      objectResolver: FixedStashObjectResolver(objectID: objectID)
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue,
      gitCoordinatedRepositoryRefresh: refresh.refresh,
      gitStashMutationService: service
    )
    let resolved = await waitUntilGitContext {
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
    let stashPresented = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .nativeStashTargets.isEmpty == false
    }
    XCTAssertTrue(stashPresented)
    let model = try focusedGitModel(in: runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    let sourcePaneID = try XCTUnwrap(runtime.currentActionContext().selectedPane?.id)
    XCTAssertEqual(
      runtime.openChangesPaneFromFocusedGitContext(
        actionContext: runtime.currentActionContext()
      ),
      .succeeded
    )
    let changesPane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }
    )
    let changesPaneID = changesPane.id
    _ = runtime.diffRuntimeCoordinator.paneContentRenderer(claimPaneFocus: { _ in true })(
      PaneContentRenderRequest(
        workspaceTabID: runtime.workspaceTabStore.selectedTabID,
        paneContentID: changesPaneID,
        displayIndex: changesPane.displayIndex,
        title: changesPane.fallbackTitle,
        kind: .changes,
        paneContent: changesPane,
        isVisible: true,
        isKeyboardFocused: false
      )
    )
    guard
      case .succeeded = runtime.focusPaneKeyboardOwner(
        sourcePaneID,
        context: runtime.currentActionContext(),
        reason: .paneFocusAction
      )
    else {
      return XCTFail("Expected source terminal focus to succeed")
    }
    await runtime.reconcileGitFocusedRepoRuntime()
    await refresh.suspendNextMutation()

    let action = Task { @MainActor in
      try await runtime.actionDispatcher.dispatchAsync(
        ActionRequest(id: "git.pop_stash", payload: ["target_id": .string(target.id)]),
        context: runtime.currentActionContext()
      )
    }
    try await commandRunner.waitUntilSuspended()
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: secondRepo.path),
      for: sourcePaneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(model.state.resolvedContext?.repoRoot, secondRepoRoot)
    await commandRunner.release()
    try await refresh.waitUntilMutationSuspended()
    await refresh.releaseMutation()
    let result = try await action.value

    guard case .failed(let failure) = result else {
      return XCTFail("Expected superseded originating receipt: \(result)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "git_stash_action_superseded")
    let commandCount = await commandRunner.count
    XCTAssertEqual(commandCount, 1)
    let mutationRepositoryID = await refresh.lastMutationRepositoryID()
    XCTAssertEqual(mutationRepositoryID, snapshot.repositoryID)
    let mutationReceipts = await refresh.lastMutationReceipts()
    XCTAssertTrue(
      mutationReceipts.contains {
        guard case .changesPane(let receipt) = $0 else { return false }
        return receipt.paneContentID == changesPaneID
          && receipt.acceptedSlices.contains(.workingTree)
      }
    )
    XCTAssertNotNil(runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID))
    let terminalTrace = try XCTUnwrap(
      traceLines.lines.last {
        $0.contains("\"name\":\"git.stash.mutation\"")
          && $0.contains("\"result\":\"refresh_not_accepted\"")
      }
    )
    for field in [
      "repository.identity", "surface.receipt", "source.kind", "source.fingerprint",
      "operation.family", "request.id", "operation.id", "context.generation",
      "presentation.generation", "confirmation.phase", "refresh.slices", "duration.ms",
      "diagnostic.code",
    ] {
      XCTAssertTrue(terminalTrace.contains(field), "Missing trace field \(field)")
    }
    XCTAssertTrue(terminalTrace.contains("\"status\":\"failed\""))
    XCTAssertFalse(terminalTrace.contains("\"duration.ms\":0"))
    let activity = try XCTUnwrap(
      try runtime.activityEventStore.recent(limit: 20).first {
        $0.draft.actionID == ActionID("git.pop_stash")
      }?.draft
    )
    for field in [
      "repository_identity", "surface_receipt", "source_kind", "opaque_source_fingerprint",
      "operation_family", "request_id", "operation_id", "context_generation",
      "presentation_generation", "duration_ms",
    ] {
      XCTAssertNotNil(activity.metadata[field], "Missing Activity field \(field)")
    }
    XCTAssertEqual(activity.context.repoPath, repo.path)
    XCTAssertNotNil(activity.metadata["display_name"])
    var diagnosticMetadata = activity.metadata
    diagnosticMetadata.removeValue(forKey: "display_name")
    let privateEvidence = terminalTrace + String(describing: diagnosticMetadata)
    for forbidden in [repo.path, secondRepo.path, "stash@{0}", objectID.rawValue, "captured"] {
      XCTAssertFalse(privateEvidence.contains(forbidden))
    }
  }

  func testNativeStashActionsApplyCleanAndPromptForDirtyApplyAndDrop() async throws {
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
    try runCapturedGit(["stash", "push", "-m", "sensitive-runtime-stash"], in: repo)
    let traceLines = InMemoryTraceLineSink()
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: traceLines.enqueue
    )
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
    let presented = await waitUntilGitContext(timeout: 30) {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .nativeStashTargets.isEmpty == false
    }
    XCTAssertTrue(presented)
    var target = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)

    let cleanApply = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
      context: runtime.currentActionContext()
    )
    guard case .succeeded = cleanApply else {
      return XCTFail("Expected clean Apply to execute after accepted refresh: \(cleanApply)")
    }
    let successfulMutationTraces = traceLines.lines.filter {
      $0.contains("\"name\":\"git.stash.mutation\"")
        && ($0.contains("\"result\":\"started\"") || $0.contains("\"result\":\"succeeded\""))
    }
    XCTAssertEqual(successfulMutationTraces.count, 2)
    XCTAssertFalse(successfulMutationTraces.contains { $0.contains("\"status\":\"failed\"") })

    target = try XCTUnwrap(try focusedGitModel(in: runtime).nativeStashTargets.first)
    let dirtyApply = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string(target.id)]),
      context: runtime.currentActionContext()
    )
    guard case .requiresConfirmation(let applyPrompt) = dirtyApply else {
      return XCTFail("Expected dirty Apply confirmation: \(dirtyApply)")
    }
    XCTAssertFalse(applyPrompt.destructive)
    XCTAssertTrue(applyPrompt.title.contains("Apply"))

    let drop = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(id: "git.drop_stash", payload: ["target_id": .string(target.id)]),
      context: runtime.currentActionContext()
    )
    guard case .requiresConfirmation(let dropPrompt) = drop else {
      return XCTFail("Expected Drop confirmation: \(drop)")
    }
    XCTAssertTrue(dropPrompt.destructive)
    XCTAssertTrue(dropPrompt.title.contains("Drop"))
  }

  func testStashMutationOwnershipExcludesSameRepositoryAndAllowsDifferentRepositories() {
    var ownership = GitStashMutationOwnership()
    let firstRepository = GitRepositoryID(root: "/tmp/ownership-a/../ownership-a")
    let canonicalFirstRepository = GitRepositoryID(root: "/tmp/ownership-a")
    let secondRepository = GitRepositoryID(root: "/tmp/ownership-b")
    let firstOperation = GitOperationID("operation-a")
    let secondOperation = GitOperationID("operation-b")

    XCTAssertTrue(ownership.claim(firstRepository, operationID: firstOperation))
    XCTAssertFalse(ownership.claim(canonicalFirstRepository, operationID: secondOperation))
    XCTAssertTrue(ownership.claim(secondRepository, operationID: secondOperation))
    ownership.release(canonicalFirstRepository, operationID: firstOperation)
    XCTAssertTrue(ownership.claim(canonicalFirstRepository, operationID: secondOperation))
  }

  func testNativeStashTargetsAreOpaqueCurrentHistoryPresentationAuthority() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)

    XCTAssertFalse(target.id.contains(target.entry.ref))
    XCTAssertFalse(target.id.contains(target.entry.objectID.rawValue))
    XCTAssertFalse(target.id.contains(target.entry.subject))
    let resolvedTarget = await setup.runtime.gitFocusedRepoRuntimeStore.nativeStashTarget(
      targetID: target.id,
      context: setup.runtime.currentActionContext()
    )
    XCTAssertEqual(resolvedTarget, target)

    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(
        .changes,
        context: setup.runtime.currentActionContext()
      ),
      .succeeded
    )
    let hiddenTarget = await setup.runtime.gitFocusedRepoRuntimeStore.nativeStashTarget(
      targetID: target.id,
      context: setup.runtime.currentActionContext()
    )
    XCTAssertNil(hiddenTarget)
  }

  func testNativeStashOpenDoesNotRecordReadSuccessBeforeCapturedAcquisition() async throws {
    let sensitiveSubject = "sensitive-stash-subject"
    let setup = try await makeCapturedStashRuntime(
      stashes: [
        GitStashEntry(
          ref: "stash@{0}",
          index: 0,
          objectID: try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
          subject: sensitiveSubject
        )
      ]
    )
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded
    )
    let target = try XCTUnwrap(try focusedGitModel(in: setup.runtime).nativeStashTargets.first)

    _ = await setup.runtime.openNativeGitDiff(
      actionContext: setup.runtime.currentActionContext(),
      targetID: target.id,
      stash: true
    )

    let events = try setup.runtime.activityEventStore.recent(limit: 20)
    XCTAssertFalse(
      events.contains { $0.draft.actionID == ActionID("git.open_stash_diff") }
    )
  }

  func testCapturedStashOpenRejectsMissingNativeRowAtEntryAndRefreshesStash() async throws {
    let setup = try await makeCapturedStashRuntime(stashes: [])
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let initialPaneCount = setup.runtime.workspaceTabStore.selectedTab?.paneContents.count
    let refreshCount = await setup.refreshProbe.coordinatedCount
    var focusedPaneIDs: [PaneContentID] = []

    let result = await setup.runtime.gitRuntimeCoordinator
      .openCapturedChangesPaneFromFocusedContext(
        actionContext: setup.runtime.currentActionContext(),
        source: setup.source,
        currentActionContext: { setup.runtime.currentActionContext() },
        tabStore: { _ in setup.runtime.workspaceTabStore },
        focusPane: { paneID, _, _ in focusedPaneIDs.append(paneID) }
      )

    XCTAssertEqual(result, capturedSourceStaleResult())
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.count, initialPaneCount)
    XCTAssertEqual(focusedPaneIDs, [])
    let refreshObservation = await setup.refreshProbe.coordinatedObservation()
    XCTAssertGreaterThan(refreshObservation.count, refreshCount)
    XCTAssertEqual(refreshObservation.lastRequest?.requestedSlices, [.stash])
  }

  func testCapturedStashOpenRejectsSameSelectorWithNewObjectAtEntryAndRefreshesStash()
    async throws
  {
    let replacement = try GitObjectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    let setup = try await makeCapturedStashRuntime(
      stashes: [
        GitStashEntry(
          ref: "stash@{0}",
          index: 0,
          objectID: replacement,
          subject: "replacement"
        )
      ]
    )
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let initialPaneCount = setup.runtime.workspaceTabStore.selectedTab?.paneContents.count
    let refreshCount = await setup.refreshProbe.coordinatedCount
    var focusedPaneIDs: [PaneContentID] = []

    let result = await setup.runtime.gitRuntimeCoordinator
      .openCapturedChangesPaneFromFocusedContext(
        actionContext: setup.runtime.currentActionContext(),
        source: setup.source,
        currentActionContext: { setup.runtime.currentActionContext() },
        tabStore: { _ in setup.runtime.workspaceTabStore },
        focusPane: { paneID, _, _ in focusedPaneIDs.append(paneID) }
      )

    XCTAssertEqual(result, capturedSourceStaleResult())
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.count, initialPaneCount)
    XCTAssertEqual(focusedPaneIDs, [])
    let refreshObservation = await setup.refreshProbe.coordinatedObservation()
    XCTAssertGreaterThan(refreshObservation.count, refreshCount)
    XCTAssertEqual(refreshObservation.lastRequest?.requestedSlices, [.stash])
  }

  func testCapturedStashOpenRejectsFocusChangeDuringObjectPreflight() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let resolver = SuspendedStashObjectIDResolver()
    let initialPaneCount = setup.runtime.workspaceTabStore.selectedTab?.paneContents.count
    var focusedPaneIDs: [PaneContentID] = []

    let open = Task { @MainActor in
      await setup.runtime.gitRuntimeCoordinator.openCapturedChangesPaneFromFocusedContext(
        actionContext: setup.runtime.currentActionContext(),
        source: setup.source,
        currentActionContext: { setup.runtime.currentActionContext() },
        stashObjectIDResolver: resolver.resolve,
        tabStore: { _ in setup.runtime.workspaceTabStore },
        focusPane: { paneID, _, _ in focusedPaneIDs.append(paneID) }
      )
    }
    try await resolver.waitUntilSuspended()
    try replaceSelectedPane(
      in: setup.runtime,
      withKind: .browser,
      browserContext: BrowserPaneContext(currentURL: URL(string: "https://example.test"))
    )
    await setup.runtime.reconcileGitFocusedRepoRuntime()
    await resolver.resume(with: setup.objectID)
    let result = await open.value

    XCTAssertEqual(result, capturedSourceStaleResult())
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.count, initialPaneCount)
    XCTAssertEqual(focusedPaneIDs, [])
  }

  func testCapturedStashOpenRejectsNativeRowDisappearanceDuringObjectPreflight() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let resolver = SuspendedStashObjectIDResolver()
    let initialPaneCount = setup.runtime.workspaceTabStore.selectedTab?.paneContents.count
    var focusedPaneIDs: [PaneContentID] = []

    let open = Task { @MainActor in
      await setup.runtime.gitRuntimeCoordinator.openCapturedChangesPaneFromFocusedContext(
        actionContext: setup.runtime.currentActionContext(),
        source: setup.source,
        currentActionContext: { setup.runtime.currentActionContext() },
        stashObjectIDResolver: resolver.resolve,
        tabStore: { _ in setup.runtime.workspaceTabStore },
        focusPane: { paneID, _, _ in focusedPaneIDs.append(paneID) }
      )
    }
    try await resolver.waitUntilSuspended()
    let context = try resolvedContext(in: setup.runtime)
    let model = try focusedGitModel(in: setup.runtime)
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: context.workspaceID,
      workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      resolvedContextGeneration: context.contextGeneration,
      terminalProviderGeneration: context.terminalProviderGeneration,
      repositoryID: context.repositoryID,
      repoRoot: context.repoRoot
    )
    let refreshed = GitRepositorySnapshot(
      repositoryID: context.repositoryID,
      displayName: "captured",
      availability: GitRepositoryAvailability(state: .available)
    )
    let request = GitRefreshRequest(
      repoRoot: context.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: 2
    )
    model.publishCoordinatedRefresh(
      GitRepositoryRefreshOutcome(
        request: request,
        snapshot: refreshed,
        model: GitRepositoryStoreModel(
          repoRoot: context.repoRoot,
          currentSnapshot: refreshed,
          lastKnownGoodSnapshot: refreshed
        ),
        error: nil
      ),
      receipt: receipt,
      effect: GitRepositoryRefreshEffect(
        repositorySlices: [.stash],
        triggers: [.context],
        requestCount: 1
      ),
      slices: [.stash]
    )
    await resolver.resume(with: setup.objectID)
    let result = await open.value

    XCTAssertEqual(result, capturedSourceStaleResult())
    XCTAssertEqual(
      setup.runtime.workspaceTabStore.selectedTab?.paneContents.count, initialPaneCount)
    XCTAssertEqual(focusedPaneIDs, [])
  }

  func makeCapturedStashRuntime(
    stashes: [GitStashEntry]? = nil,
    history: [GitHistoryEntry] = [],
    latestCommit: GitHistoryEntry? = nil,
    realStash: Bool = false,
    stashSubject: String = "captured",
    stashMutationService: GitStashMutationService? = nil,
    lineSink: @escaping @Sendable (String) -> Void = { _ in },
    capturedDiffAcquisition:
      ChangesPaneRuntimeDependencies.CapturedDiffAcquisition? = nil
  ) async throws -> (
    runtime: IbudoRuntime,
    repo: URL,
    objectID: GitObjectID,
    source: CapturedDiffSource,
    refreshProbe: CapturedRepositoryRefreshProbe
  ) {
    let repo = try makeGitRepository()
    let repoRoot = canonicalPath(repo)
    let objectID =
      try realStash
      ? makeCapturedStashObjectID(in: repo)
      : GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let repositorySnapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: "captured",
      branch: GitBranchSnapshot(latestCommit: latestCommit),
      recentHistory: history,
      stashes: stashes ?? [
        GitStashEntry(
          ref: "stash@{0}",
          index: 0,
          objectID: objectID,
          subject: stashSubject
        )
      ],
      availability: GitRepositoryAvailability(state: .available)
    )
    let refreshProbe = CapturedRepositoryRefreshProbe(
      repoRoot: repoRoot,
      snapshot: repositorySnapshot
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      lineSink: lineSink,
      gitRepositoryRefresh: { request in
        await refreshProbe.refresh(request)
      },
      gitCoordinatedRepositoryRefresh: { request, repositoryStore in
        await refreshProbe.coordinatedRefresh(
          request,
          repositoryStore: repositoryStore
        )
      },
      gitCapturedDiffAcquisition: capturedDiffAcquisition,
      gitStashMutationService: stashMutationService
    )
    let resolved = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.snapshot?.availability.state == .available
    }
    XCTAssertTrue(resolved)
    return (
      runtime,
      repo,
      objectID,
      .stash(ref: "stash@{0}", objectID: objectID),
      refreshProbe
    )
  }

  private func capturedSourceStaleResult() -> GitActionResult {
    .unavailable(
      ActionUnavailable(
        reason: "The selected Git item is no longer current. Refresh and use the current row.",
        diagnosticCode: "git_captured_source_stale"
      )
    )
  }
}

actor CapturedRepositoryRefreshProbe {
  private let repoRoot: String
  private let snapshot: GitRepositorySnapshot
  private(set) var requests: [GitFocusedRepoRuntimeRefreshRequest] = []
  private var coordinatedRequests: [GitCoalescedRefreshRequest] = []
  private var nextRefreshError: GitContractError?

  init(repoRoot: String, snapshot: GitRepositorySnapshot) {
    self.repoRoot = repoRoot
    self.snapshot = snapshot
  }

  var count: Int { requests.count }
  var coordinatedCount: Int { coordinatedRequests.count }

  func lastRequest() -> GitFocusedRepoRuntimeRefreshRequest? {
    requests.last
  }

  func failNextRefresh(with error: GitContractError) {
    nextRefreshError = error
  }

  func coordinatedObservation() -> (
    count: Int,
    lastRequest: GitCoalescedRefreshRequest?
  ) {
    (coordinatedRequests.count, coordinatedRequests.last)
  }

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) -> GitRepositoryRefreshOutcome {
    requests.append(request)
    if let error = nextRefreshError {
      nextRefreshError = nil
      return GitRepositoryRefreshOutcome(
        request: GitRefreshRequest(
          repoRoot: request.repoRoot,
          requestID: GitRequestID(UUID().uuidString),
          refreshGeneration: requests.count
        ),
        snapshot: nil,
        model: nil,
        error: error
      )
    }
    return GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: request.repoRoot,
        requestID: GitRequestID(UUID().uuidString),
        refreshGeneration: requests.count
      ),
      snapshot: snapshot,
      model: GitRepositoryStoreModel(
        repoRoot: repoRoot,
        currentSnapshot: snapshot,
        lastKnownGoodSnapshot: snapshot
      ),
      error: nil
    )
  }

  func coordinatedRefresh(
    _ request: GitCoalescedRefreshRequest,
    repositoryStore _: GitRepositoryStore
  ) -> GitRepositoryRefreshOutcome? {
    coordinatedRequests.append(request)
    return GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: repoRoot,
        requestID: GitRequestID(UUID().uuidString),
        refreshGeneration: coordinatedRequests.count
      ),
      snapshot: snapshot,
      model: GitRepositoryStoreModel(
        repoRoot: repoRoot,
        currentSnapshot: snapshot,
        lastKnownGoodSnapshot: snapshot
      ),
      error: nil
    )
  }
}

private actor SuspendedMutationCoordinatedRefresh {
  private let snapshots: [GitRepositoryID: GitRepositorySnapshot]
  private var shouldSuspendMutation = false
  private var mutationSuspended = false
  private var suspendedWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?
  private var mutationReceipts: Set<GitRefreshConsumerReceipt> = []
  private var mutationRepositoryID: GitRepositoryID?

  init(snapshots: [GitRepositoryID: GitRepositorySnapshot]) {
    self.snapshots = snapshots
  }

  func suspendNextMutation() {
    shouldSuspendMutation = true
  }

  func refresh(
    _ request: GitCoalescedRefreshRequest,
    repositoryStore: GitRepositoryStore
  ) async -> GitRepositoryRefreshOutcome? {
    if shouldSuspendMutation, request.effect.triggers.contains(.mutation) {
      mutationRepositoryID = request.acquisition.repositoryID
      mutationReceipts = request.consumerReceipts
      shouldSuspendMutation = false
      mutationSuspended = true
      suspendedWaiters.forEach { $0.resume() }
      suspendedWaiters = []
      await withCheckedContinuation { releaseContinuation = $0 }
    }
    let storeRequest = await repositoryStore.beginRefresh(
      repoRoot: request.acquisition.repositoryID.root,
      slices: request.requestedSlices
    )
    guard let snapshot = snapshots[request.acquisition.repositoryID] else { return nil }
    return await repositoryStore.completeRefresh(
      request: storeRequest,
      result: .success(snapshot),
      slices: request.requestedSlices,
      ownershipLease: request.ownershipLease
    )
  }

  func lastMutationReceipts() -> Set<GitRefreshConsumerReceipt> {
    mutationReceipts
  }

  func lastMutationRepositoryID() -> GitRepositoryID? {
    mutationRepositoryID
  }

  func waitUntilMutationSuspended() async throws {
    if mutationSuspended { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.awaitMutationSuspension() }
      group.addTask {
        try await Task.sleep(for: .seconds(2))
        throw NSError(domain: "SuspendedMutationCoordinatedRefresh", code: 1)
      }
      _ = try await group.next()
      group.cancelAll()
    }
  }

  private func awaitMutationSuspension() async {
    if mutationSuspended { return }
    await withCheckedContinuation { suspendedWaiters.append($0) }
  }

  func releaseMutation() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}

private actor ChangedFinalStashPreflightObserver: GitStashPreflightObserving {
  private var observationCount = 0
  private var finalPreflightReached = false
  private var finalPreflightWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func observe(repoRoot _: String, requestID _: GitRequestID) async throws
    -> GitStashPreflightObservation
  {
    observationCount += 1
    if observationCount == 3 {
      finalPreflightReached = true
      finalPreflightWaiters.forEach { $0.resume() }
      finalPreflightWaiters = []
      await withCheckedContinuation { continuation in
        releaseContinuation = continuation
      }
    }
    let dirty = observationCount >= 3
    return GitStashPreflightObservation(
      workingTree: GitWorkingTreeSnapshot(statusBuckets: dirty ? [.unstaged] : []),
      supportState: .supported,
      stateGeneration: dirty ? 2 : 1
    )
  }

  func waitForFinalPreflight() async throws {
    if finalPreflightReached { return }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask { await self.awaitFinalPreflight() }
      group.addTask {
        try await ContinuousClock().sleep(for: .seconds(2))
        throw NSError(
          domain: "ChangedFinalStashPreflightObserver",
          code: 1,
          userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for final stash preflight."]
        )
      }
      _ = try await group.next()
      group.cancelAll()
    }
  }

  private func awaitFinalPreflight() async {
    if finalPreflightReached { return }
    await withCheckedContinuation { continuation in
      finalPreflightWaiters.append(continuation)
    }
  }

  func releaseFinalPreflight() {
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}

private actor SuspendedStashObjectIDResolver {
  private var continuation: CheckedContinuation<GitObjectID, any Error>?

  func resolve(
    repoRoot _: String,
    selector _: String,
    requestID _: GitRequestID
  ) async throws -> GitObjectID {
    try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func waitUntilSuspended() async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while continuation == nil {
      guard ContinuousClock.now < deadline else {
        throw SuspendedStashResolverWaitError.timedOutWaitingForPreflightSuspension
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  func resume(with objectID: GitObjectID) {
    continuation?.resume(returning: objectID)
    continuation = nil
  }
}

private enum SuspendedStashResolverWaitError: Error {
  case timedOutWaitingForPreflightSuspension
}
