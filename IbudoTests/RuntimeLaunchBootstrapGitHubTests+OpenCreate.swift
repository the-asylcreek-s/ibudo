import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// A fresh launch: saved binding, cached metadata, and no Sync. The "+" click must still open the
/// sheet, and the sheet's loading step decides whether a pull request can be created.
extension RuntimeLaunchBootstrapGitHubTests {
  func testCreateOpensWithoutSyncThenRefreshesMetadataAndLoads() async throws {
    try await withOpenCreateFixture(upstream: false) { fixture in
      XCTAssertEqual(fixture.coordinator.availability(fixture.createRequest, context: fixture.actionContext), .available)
      XCTAssertEqual(fixture.open(), .succeeded)
      let sheetOpened = await waitUntilGitContext {
        fixture.production.modalCoordinator.windowForTesting != nil
      }
      XCTAssertTrue(sheetOpened)
      let state = try XCTUnwrap(fixture.state)
      try await fixture.waitUntilMetadataReadIsHeld()

      XCTAssertTrue(state.isLoading)
      XCTAssertEqual(state.presentation.repositoryTitle, "owner/repository")
      XCTAssertEqual(state.presentation.defaultBaseRefName, "")
      XCTAssertFalse(state.canSubmit)
      let metadataWhileLoading = await fixture.store.model(for: fixture.localRepositoryID)?.metadata
      XCTAssertNotEqual(metadataWhileLoading?.source, .runtime)

      await fixture.metadataGate.release()
      let loaded = await waitUntilGitContext { !state.isLoading }
      XCTAssertTrue(loaded)
      let metadata = await fixture.store.model(for: fixture.localRepositoryID)?.metadata
      XCTAssertEqual(metadata?.source, .runtime)
      let metadataReads = await fixture.metadataGate.reads
      XCTAssertEqual(metadataReads, 1)
      XCTAssertNil(state.feedback)
      XCTAssertEqual(state.presentation.defaultBaseRefName, "main")
      XCTAssertEqual(state.baseBranches.map(\.fullRefName), ["refs/remotes/team/main"])
      XCTAssertEqual(state.title, "Feature title")
      try await fixture.finish()
    }
  }

  func testCreateOnPublishedBranchRefreshesMetadataAndCurrentWithoutSync() async throws {
    try await withOpenCreateFixture(upstream: true) { fixture in
      let focused = try XCTUnwrap(
        fixture.runtime.gitFocusedRepoRuntimeStore.model(for: fixture.context.workspaceTabID))
      let panel = GitPanelPullRequestModel(
        projection: nativeGitHubPullRequestsProjection(focused), isAttached: true)
      XCTAssertTrue(panel.showsCreate)

      XCTAssertEqual(fixture.open(), .succeeded)
      let state = try await fixture.waitForLoadedSheet()

      let model = await fixture.store.model(for: fixture.localRepositoryID)
      XCTAssertEqual(model?.metadata.source, .runtime)
      XCTAssertEqual(model?.current.source, .runtime)
      let currentReads = await fixture.currentGate.reads
      XCTAssertEqual(currentReads, 1)
      XCTAssertNil(state.feedback)
      XCTAssertEqual(state.baseBranches.map(\.fullRefName), ["refs/remotes/team/main"])
      try await fixture.finish()
    }
  }

  /// `validatedAuthority` deliberately accepts a branch whose current pull request exists
  /// (`requiresSelectedBaseValidation`), so the loading step does not refuse it.
  func testCreateOnBranchWithExistingPullRequestStillLoadsTheSheet() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let existing = try Self.pullRequest(repositoryID: repositoryID)
    try await withOpenCreateFixture(upstream: true, currentPullRequest: existing) { fixture in
      XCTAssertEqual(fixture.open(), .succeeded)
      let state = try await fixture.waitForLoadedSheet()

      XCTAssertNil(state.feedback)
      XCTAssertEqual(state.baseBranches.map(\.fullRefName), ["refs/remotes/team/main"])
      try await fixture.finish()
    }
  }

  func testCreateShowsLoadFailureWhenMetadataRefreshFails() async throws {
    try await withOpenCreateFixture(upstream: false, metadataFails: true) { fixture in
      XCTAssertEqual(fixture.open(), .succeeded)
      let state = try await fixture.waitForLoadedSheet()

      XCTAssertEqual(state.feedback, GitHubWorkflowCoordinator.createLoadFailedMessage)
      XCTAssertFalse(state.canSubmit)
      XCTAssertTrue(fixture.production.createSessions.isEmpty)
      let gitRequests = await fixture.runner.requestCount()
      XCTAssertEqual(gitRequests, 0)
      try await fixture.finish()
    }
  }

  func testCreateShowsLoadFailureWhenCurrentPullRequestRefreshFails() async throws {
    try await withOpenCreateFixture(upstream: true, currentFails: true) { fixture in
      XCTAssertEqual(fixture.open(), .succeeded)
      let state = try await fixture.waitForLoadedSheet()

      XCTAssertEqual(state.feedback, GitHubWorkflowCoordinator.createLoadFailedMessage)
      XCTAssertFalse(state.canSubmit)
      try await fixture.finish()
    }
  }

  func testCreateShowsLoadFailureWhenBranchesNeverLoad() async throws {
    try await withOpenCreateFixture(upstream: false, hasBranches: false) { fixture in
      fixture.production.createBranchWait = .milliseconds(100)
      XCTAssertEqual(fixture.open(), .succeeded)
      let state = try await fixture.waitForLoadedSheet()

      XCTAssertEqual(state.feedback, GitHubWorkflowCoordinator.createLoadFailedMessage)
      XCTAssertFalse(state.canSubmit)
      try await fixture.finish()
    }
  }

  func testCreateShowsRepositoryChangedWhenTargetChangesWhileLoading() async throws {
    try await withOpenCreateFixture(upstream: false) { fixture in
      XCTAssertEqual(fixture.open(), .succeeded)
      try await fixture.waitUntilMetadataReadIsHeld()
      // A different local head replaces the captured target while the metadata read is held.
      let moved = Self.gitContext(
        localRepositoryID: fixture.localRepositoryID, tabID: fixture.context.workspaceTabID,
        generation: fixture.context.contextGeneration,
        localObjectID: String(repeating: "c", count: 40), upstreamRemoteName: nil)
      _ = fixture.coordinator.captureLocalContext(moved)
      await fixture.metadataGate.release()
      let state = try await fixture.waitForLoadedSheet()

      XCTAssertEqual(state.feedback, GitHubWorkflowCoordinator.createRepositoryChangedMessage)
      XCTAssertFalse(state.canSubmit)
      try await fixture.finish()
    }
  }

  func testRefusedCreateOpenReturnsAReasonTheCallerCanShow() async throws {
    try await withOpenCreateFixture(upstream: false) { fixture in
      XCTAssertEqual(
        fixture.coordinator.openCreatePullRequest(targetID: "missing", context: fixture.actionContext),
        .unavailable(GitHubActionHandlers.missingTarget()))
      fixture.coordinator.isTerminating = true
      XCTAssertEqual(
        fixture.open(), .unavailable(GitHubWorkflowCoordinator.terminationUnavailable()))
      fixture.coordinator.isTerminating = false
    }
  }

  private func withOpenCreateFixture(
    upstream: Bool, metadataFails: Bool = false, currentFails: Bool = false,
    currentPullRequest: GitHubPullRequestSummary? = nil, hasBranches: Bool = true,
    _ body: @MainActor (OpenCreateFixture) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = GitHubProductionModalTerminationRunner()
    let runtime = try makeProductionReconciliationRuntime(
      database: StorageTestFixture.migratedDatabase(), directory: directory, runner: runner)
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let actionContext = Self.actionContext(context)
    let originWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    originWindow.isReleasedWhenClosed = false
    let originResponder = NSView(frame: .zero)
    originWindow.contentView?.addSubview(originResponder)
    originWindow.makeKeyAndOrderFront(nil)
    _ = originWindow.makeFirstResponder(originResponder)
    AppShellRouteContextProvider.registerActionContext(for: originWindow) { actionContext }
    defer { originWindow.close() }

    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let metadata = try GitHubRepositoryMetadata(
      repositoryID: repositoryID, url: URL(string: "https://github.com/owner/repository")!,
      defaultBranch: "main")
    let metadataGate = GitHubReadGate(armed: true)
    let currentGate = GitHubReadGate(armed: false)
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in GitHubCachedProjection(value: metadata, freshness: .fresh) },
      saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil },
      saveCurrent: { _, _, _ in }, loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in repositoryID }, saveBinding: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in
          await metadataGate.enter()
          if metadataFails { throw GitHubServiceError.malformedOutput }
          return metadata
        },
        current: { _ in
          await currentGate.enter()
          if currentFails { throw GitHubServiceError.malformedOutput }
          return currentPullRequest
        },
        list: { _ in [] }),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved, saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let reference = GitHubWorkflowExecutorReference()
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolvePublishedHead: { _, upstream in
        try GitHubHeadRefIdentity(
          repositoryID: repositoryID, fullRef: upstream.headFullRef,
          objectID: upstream.remoteTrackingObjectID)
      },
      executorReference: reference,
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let objectID = try GitObjectID(String(repeating: "b", count: 40))
    let gitRunner = GitHubPresentationRefreshGitRunner(
      fullRef: "refs/heads/topic", objectID: objectID)
    let production = GitHubProductionWorkflowCoordinator(
      executor: runner, gitRunner: gitRunner, operationQueue: runtime.gitOperationQueue,
      operationCoordinator: runtime.gitHubOperationCoordinator,
      runCleanup: runtime.gitHubRunCleanup, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      runtimeProvider: { runtime })
    reference.bindProduction(production)
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)

    let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID))
    if hasBranches {
      model.branchPaletteValue = GitBranchPaletteValue(
        workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
        sourcePaneContentID: context.sourcePaneContentID, repositoryID: context.repositoryID,
        repoRoot: context.repositoryID.root, contextGeneration: context.contextGeneration,
        branches: [
          GitBranchEntry(
            fullRefName: "refs/heads/topic", displayName: "topic", kind: .local,
            objectID: objectID, isCurrent: true),
          GitBranchEntry(
            fullRefName: "refs/remotes/team/main", displayName: "main", kind: .remoteTracking,
            objectID: try GitObjectID(String(repeating: "a", count: 40)), remoteName: "team"),
        ], acceptedBranchValueAt: Date())
    } else {
      model.branchPaletteValue = GitBranchPaletteValue()
    }
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration, upstreamRemoteName: upstream ? "team" : nil)
    let targetID = coordinator.captureLocalContext(attached)
    let ready = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(ready)

    let fixture = OpenCreateFixture(
      coordinator: coordinator, production: production, store: store, runtime: runtime,
      runner: gitRunner, context: context, targetID: targetID, actionContext: actionContext,
      localRepositoryID: context.repositoryID, metadataGate: metadataGate,
      currentGate: currentGate)
    do {
      try await body(fixture)
    } catch {
      // A failed body skips its own finish(); close the sheet so later tests don't inherit it.
      await fixture.abandon()
      throw error
    }
  }
}

actor GitHubReadGate {
  private var armed: Bool
  private var continuation: CheckedContinuation<Void, Never>?
  private(set) var reads = 0

  init(armed: Bool) { self.armed = armed }

  func waitUntilHeld(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("metadata read to be held", file: file, line: line) {
      continuation != nil
    }
  }

  func enter() async {
    reads += 1
    guard armed else { return }
    await withCheckedContinuation { continuation = $0 }
  }

  func release() {
    armed = false
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
private struct OpenCreateFixture {
  let coordinator: GitHubWorkflowCoordinator
  let production: GitHubProductionWorkflowCoordinator
  let store: GitHubRepositoryStore
  let runtime: IbudoRuntime
  let runner: GitHubPresentationRefreshGitRunner
  let context: GitFocusedRepoContext
  let targetID: String
  let actionContext: ActionContextSnapshot
  let localRepositoryID: GitRepositoryID
  let metadataGate: GitHubReadGate
  let currentGate: GitHubReadGate

  var state: GitHubCreatePullRequestFormState? { production.modalCoordinator.createStateForTesting }

  var createRequest: ActionRequest {
    ActionRequest(
      id: "github.open_create_pull_request_modal",
      payload: ["target_id": .string(targetID)])
  }

  func open() -> GitActionResult {
    coordinator.openCreatePullRequest(targetID: targetID, context: actionContext)
  }

  func waitUntilMetadataReadIsHeld(
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await metadataGate.waitUntilHeld(file: file, line: line)
  }

  /// Releases the held metadata read, then waits until the sheet has finished loading or failed.
  func waitForLoadedSheet() async throws -> GitHubCreatePullRequestFormState {
    let sheetOpened = await waitUntilGitContext {
      production.modalCoordinator.windowForTesting != nil
    }
    XCTAssertTrue(sheetOpened)
    await metadataGate.release()
    let state = try XCTUnwrap(self.state)
    let finished = await waitUntilGitContext(timeout: 5) { !state.isLoading }
    XCTAssertTrue(finished)
    return state
  }

  func abandon() async {
    await metadataGate.release()
    await currentGate.release()
    try? await finish()
  }

  func finish() async throws {
    production.modalCoordinator.cancelForTesting()
    await runner.resumeRefresh()
    try await waitForGitTest("presentation tasks to drain") {
      production.presentationTasks.isEmpty
    }
  }
}
