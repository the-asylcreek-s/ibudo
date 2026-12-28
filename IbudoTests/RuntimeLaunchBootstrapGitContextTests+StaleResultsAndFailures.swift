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
final class RuntimeLaunchBootstrapGitStaleResultsTests: RuntimeLaunchBootstrapGitContextTestCase {
  func testStageFailurePreservesSnapshotExposesInlineFailureAndRecordsActivity() async throws {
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
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in
        throw GitContractError(
          code: .commandFailed,
          repoRoot: request.repoRoot,
          operationFamily: .stage,
          diagnosticCode: "git_stage_failed",
          retrySuitability: .retryable,
          message: "Stage failed."
        )
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let completedStashOperation = GitOperationID("completed-stash")
    model.beginStashOperation(completedStashOperation)
    model.finishStashOperation(completedStashOperation)
    let safeSnapshot = try XCTUnwrap(try resolvedContext(in: runtime).snapshot)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )

    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode) == "git_stage_failed"
    }
    XCTAssertTrue(failed)
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot, safeSnapshot)
    XCTAssertEqual(try focusedGitModel(in: runtime).pendingRowOperations, [:])
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.category, .git)
    XCTAssertEqual(event.eventType, "git.stage_file.failed")
    XCTAssertEqual(event.actionID, "git.stage_file")
    XCTAssertEqual(event.diagnosticCode, "git_stage_failed")
    XCTAssertEqual(event.context.scopeType, .panel)
    XCTAssertEqual(event.context.scopeID, PanelModeID.git.rawValue)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )
    let cleared = await waitUntilGitContext { model.lastInlineFailure == nil }
    XCTAssertTrue(cleared)
  }

  func testManualRefreshFailureRecordsInlineFailureAndActivity() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = QueueingGitRefreshService(
      outcomes: [
        .snapshot(snapshot(repoRoot: canonicalPath(repo))),
        .failure(refreshFailedError()),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.refresh"),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.refresh"))
    )

    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode)
        == "git_refresh_failed"
    }
    XCTAssertTrue(failed)
    let event = try XCTUnwrap(try runtime.activityEventStore.recent(limit: 10).first?.draft)
    XCTAssertEqual(event.eventType, "git.refresh.failed")
    XCTAssertEqual(event.actionID, "git.refresh")
    XCTAssertEqual(event.diagnosticCode, "git_refresh_failed")
  }

  func testRefreshSuccessClearsInlineFailureAndUsesSidebarTraceNames() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let refresher = QueueingGitRefreshService(
      outcomes: [
        .snapshot(snapshot(repoRoot: canonicalPath(repo), branch: "main")),
        .failure(refreshFailedError()),
        .snapshot(snapshot(repoRoot: canonicalPath(repo), branch: "feature")),
      ]
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )
    let failed = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).lastInlineFailure) != nil
    }
    XCTAssertTrue(failed)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.refresh"),
      context: runtime.currentActionContext()
    )
    let refreshed = await waitUntilGitContext {
      runtime.currentActionContext().repo?.branch == "feature"
        && (try? focusedGitModel(in: runtime).lastInlineFailure) == nil
    }
    XCTAssertTrue(refreshed)
  }

  func testStageRejectsCapturedContextAfterSameRepoProviderGenerationChanges()
    async throws
  {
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
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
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
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    let staleActionContext = runtime.currentActionContext()
    runtime.recordToolCWD(
      localProvider(workingDirectory: repo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: staleActionContext
      ),
      .unavailable(GitActionHandlers.missingResolvedRepo())
    )
    let stageRequests = await mutations.stageRequests()
    XCTAssertEqual(stageRequests, [])
  }

  func testMutationFailuresRecordInlineFailureAndActivity() async throws {
    for operation in GitFailureOperation.allCases {
      let repo = try makeGitRepository()
      defer { try? FileManager.default.removeItem(at: repo) }
      let refresher = RecordingGitRefreshService(
        snapshots: [
          snapshot(
            repoRoot: canonicalPath(repo),
            files: [
              GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
            ]
          )
        ]
      )
      let runtime = try makeRuntime(
        defaultTerminalCWD: repo.path,
        gitRepositoryRefresh: { request in await refresher.refresh(request) },
        gitUnstageFile: { request in
          throw GitFailureOperation.unstage.error(for: request.repoRoot)
        },
        gitCommit: { request in throw GitFailureOperation.commit.error(for: request.repoRoot) }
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

      let failed = await waitUntilGitContext {
        (try? focusedGitModel(in: runtime).lastInlineFailure?.diagnosticCode)
          == operation.diagnosticCode
      }
      XCTAssertTrue(failed, operation.label)
      let event = try XCTUnwrap(
        try runtime.activityEventStore.recent(limit: 10).first?.draft,
        operation.label
      )
      XCTAssertEqual(event.eventType, operation.eventType, operation.label)
      XCTAssertEqual(event.actionID, operation.actionID, operation.label)
      XCTAssertEqual(event.diagnosticCode, operation.diagnosticCode, operation.label)
    }
  }

  func testCommitDraftClearsOnRetargetAndUnavailableTransition() async throws {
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
        "draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    runtime.recordToolCWD(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")

    XCTAssertEqual(
      runtime.gitFocusedRepoRuntimeStore.updateCommitDraft(
        "draft",
        context: runtime.currentActionContext()
      ),
      .succeeded
    )
    try replaceSelectedPane(
      in: runtime,
      withKind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
        reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
      )
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try focusedGitModel(in: runtime).commitDraft, "")
  }

  func testStaleStageCompletionDoesNotClearNewerPendingRowOrMutateCurrentRepo()
    async throws
  {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let traceLines = InMemoryTraceLineSink()
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(firstRepo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(secondRepo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(
          repoRoot: canonicalPath(secondRepo),
          files: [
            GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)
          ]
        ),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRepo.path,
      lineSink: traceLines.enqueue,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    try await mutations.waitForStageCount(1)

    runtime.recordToolCWD(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(secondRepo))
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
        context: runtime.currentActionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    try await mutations.waitForStageCount(2)

    await mutations.completeStage(at: 0, with: .success(GitOperationCompletion(refreshDomains: [])))
    let staleRecorded = await waitUntilGitContext {
      traceLines.lines.contains {
        $0.contains("\"name\":\"git.stage_file.stale_result_discarded\"")
      }
    }
    XCTAssertTrue(staleRecorded)
    XCTAssertEqual(try focusedGitModel(in: runtime).pendingRowOperations["README.md"], .stage)
    XCTAssertEqual(runtime.currentActionContext().repo?.root, canonicalPath(secondRepo))

    await mutations.completeStage(
      at: 0,
      with: .success(GitOperationCompletion(refreshDomains: [.status]))
    )
    let staged = await waitUntilGitContext {
      runtime.currentActionContext().repo?.hasStagedChanges == true
    }
    XCTAssertTrue(staged)
    XCTAssertEqual(try focusedGitModel(in: runtime).pendingRowOperations, [:])
  }

  func testStaleStageFailureDoesNotRecordFailureActivity() async throws {
    let firstRepo = try makeGitRepository()
    let secondRepo = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepo)
      try? FileManager.default.removeItem(at: secondRepo)
    }
    let refresher = RecordingGitRefreshService(
      snapshots: [
        snapshot(
          repoRoot: canonicalPath(firstRepo),
          files: [
            GitChangedFile(path: "README.md", unstagedState: .modified, bucket: .unstaged)
          ]
        ),
        snapshot(repoRoot: canonicalPath(secondRepo)),
      ]
    )
    let mutations = DeferredGitMutationService()
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRepo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) },
      gitStageFile: { request in try await mutations.stage(request) }
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)

    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      context: runtime.currentActionContext()
    )
    try await mutations.waitForStageCount(1)
    runtime.recordToolCWD(
      localProvider(workingDirectory: secondRepo.path),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()

    await mutations.completeStage(
      at: 0,
      with: .failure(
        GitContractError(
          code: .commandFailed,
          repoRoot: canonicalPath(firstRepo),
          operationFamily: .stage,
          diagnosticCode: "git_stage_failed",
          retrySuitability: .retryable,
          message: "Stage failed."
        ))
    )
    let staleDiscarded = await waitUntilGitContext {
      (try? focusedGitModel(in: runtime).pendingRowOperations) == [:]
    }
    XCTAssertTrue(staleDiscarded)
    XCTAssertNil(try focusedGitModel(in: runtime).lastInlineFailure)
    let gitActivity = try runtime.activityEventStore.recent(limit: 10).filter {
      $0.draft.category == .git
    }
    XCTAssertTrue(gitActivity.isEmpty)
  }

  func testAFailedSwitchIsToldOnceInTheBell() async throws {
    let (notices, bell) = recordingGitNotices()
    GitRuntimeComposition.notices = notices
    defer { GitRuntimeComposition.notices = nil }
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    try prepareCommittedTopicBranch(in: repo)
    let repoRoot = canonicalPath(repo)
    let branches = try ["main", "topic"].map { name in
      GitBranchEntry(
        fullRefName: "refs/heads/\(name)", displayName: name, kind: .local,
        objectID: try GitObjectID(String(repeating: "1", count: 40)), isCurrent: name == "main")
    }
    let snapshot = branchSnapshot(repoRoot: repoRoot, branches: branches)
    let refresher = RecordingGitRefreshService(snapshots: [snapshot, snapshot])
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { request in await refresher.refresh(request) }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    try Data().write(to: repo.appendingPathComponent(".git/index.lock"))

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

    guard case .failed(let failure) = result else {
      return XCTFail("Expected command-started branch failure, got \(result)")
    }
    XCTAssertTrue(failure.isAlreadyTold)
    let announced = await waitUntilGitContext {
      bell.items.first?.app == "Couldn't switch to topic"
    }
    XCTAssertTrue(announced, "\(bell.items)")
    XCTAssertEqual(bell.items.count, 1)
  }

  func testAFailedCommitReachesTheBellOnlyWhenTheGitPanelIsNotShowingIt() async throws {
    let (notices, bell) = recordingGitNotices()
    notices.isInFront = { true }
    GitRuntimeComposition.notices = notices
    defer { GitRuntimeComposition.notices = nil }
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let staged = snapshot(
      repoRoot: canonicalPath(repo),
      files: [GitChangedFile(path: "README.md", stagedState: .modified, bucket: .staged)])
    let refresher = RecordingGitRefreshService(snapshots: Array(repeating: staged, count: 6))
    let runtime = try makeRuntime(
      defaultTerminalCWD: repo.path,
      gitRepositoryRefresh: { await refresher.refresh($0) },
      gitCommit: { _ in throw GitFailureOperation.commit.error(for: repo.path) })
    let toggleGitPanel = ActionRequest(id: "workspace_tab.toggle_git_sidebar")
    _ = runtime.actionDispatcher.dispatch(toggleGitPanel, context: runtime.currentActionContext())
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().activePanelMode, .git)
    let model = try focusedGitModel(in: runtime)

    XCTAssertEqual(model.commitFromUserAction(message: "ship it"), .succeeded)
    let shownInPanel = await waitUntilGitContext { model.lastInlineFailure != nil }
    XCTAssertTrue(shownInPanel)
    XCTAssertEqual(bell.items.map(\.app), [])

    _ = runtime.actionDispatcher.dispatch(toggleGitPanel, context: runtime.currentActionContext())
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(model.commitFromUserAction(message: "ship it"), .succeeded)
    let announced = await waitUntilGitContext { bell.items.first?.app == "Couldn't commit" }
    XCTAssertTrue(announced, "\(bell.items)")
    XCTAssertEqual(bell.items.map(\.message), ["Commit failed."])
  }
}

/// Git notices as the app posts them, with nothing sent to macOS.
@MainActor
func recordingGitNotices() -> (service: ImagePasteNotificationService, bell: BellStore) {
  let bell = BellStore()
  let client = ImagePasteNotificationClient(
    authorization: { .denied }, requestAuthorization: { false }, add: { _ in })
  return (ImagePasteNotificationService(client: client, bell: bell), bell)
}

private enum GitFailureOperation: CaseIterable {
  case unstage
  case commit

  var label: String {
    switch self {
    case .unstage:
      "unstage failure"
    case .commit:
      "commit failure"
    }
  }

  var actionID: ActionID {
    switch self {
    case .unstage:
      "git.unstage_file"
    case .commit:
      "git.commit"
    }
  }

  var request: ActionRequest {
    switch self {
    case .unstage:
      ActionRequest(id: actionID, payload: ["path": .string("README.md")])
    case .commit:
      ActionRequest(id: actionID, payload: ["message": .string("ship it")])
    }
  }

  var operationFamily: GitOperationFamily {
    switch self {
    case .unstage:
      .unstage
    case .commit:
      .commit
    }
  }

  var diagnosticCode: String {
    switch self {
    case .unstage:
      "git_unstage_failed"
    case .commit:
      "git_commit_failed"
    }
  }

  var eventType: String {
    "\(actionID.rawValue).failed"
  }

  var message: String {
    switch self {
    case .unstage:
      "Unstage failed."
    case .commit:
      "Commit failed."
    }
  }

  func error(for repoRoot: String) -> GitContractError {
    GitContractError(
      code: .commandFailed,
      repoRoot: repoRoot,
      operationFamily: operationFamily,
      diagnosticCode: diagnosticCode,
      retrySuitability: .retryable,
      message: message
    )
  }
}

private actor QueueingGitRefreshService {
  enum Outcome {
    case snapshot(GitRepositorySnapshot)
    case failure(GitContractError)
  }

  private var outcomes: [Outcome]
  private var recordedRequests: [GitRefreshRequest] = []

  init(outcomes: [Outcome]) {
    self.outcomes = outcomes
  }

  func refresh(_ request: GitFocusedRepoRuntimeRefreshRequest) -> GitRepositoryRefreshOutcome {
    let outcome = outcomes.isEmpty ? nil : outcomes.removeFirst()
    let refreshRequest = GitRefreshRequest(
      repoRoot: request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: recordedRequests.count + 1,
      operationID: request.operationID,
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.sourcePaneContentID,
      panelMode: request.panelMode.rawValue,
      diffSource: request.diffSource
    )
    recordedRequests.append(refreshRequest)
    switch outcome {
    case .snapshot(let snapshot):
      return GitRepositoryRefreshOutcome(
        request: refreshRequest,
        snapshot: snapshot,
        model: GitRepositoryStoreModel(
          repoRoot: request.repoRoot,
          currentSnapshot: snapshot,
          lastKnownGoodSnapshot: snapshot
        ),
        error: nil
      )
    case .failure(let error):
      return GitRepositoryRefreshOutcome(
        request: refreshRequest,
        snapshot: nil,
        model: nil,
        error: error
      )
    case nil:
      return GitRepositoryRefreshOutcome(
        request: refreshRequest,
        snapshot: nil,
        model: nil,
        error: nil
      )
    }
  }

  func requests() -> [GitRefreshRequest] {
    recordedRequests
  }
}
