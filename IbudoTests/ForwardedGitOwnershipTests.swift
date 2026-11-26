import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest
import os

@testable import IbudoAppShell

@MainActor
final class ForwardedGitOwnershipTests: ForwardedGitWorkspaceTestCase {
  func testForwardedGitUsesOwnerAtSameRoot() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let localRuntime = fixture.runtime
    let runtime = fixture.servers
    let local = fixture.local
    let remote = fixture.remote
    let terminal = fixture.terminal
    let tabID = WorkspaceTabID("tab-a")
    let localStore = localRuntime.gitFocusedRepoRuntimeStore
    let localContext = try XCTUnwrap(localStore.model(for: tabID)?.state.resolvedContext)
    XCTAssertEqual(localContext.repoRoot, "/repo")
    XCTAssertEqual(localContext.snapshot?.workingTree.changedFiles.map(\.path), ["viewer.txt"])

    await local.pauseNextStatus()
    let lateLocalRefresh = Task {
      let context = localRuntime.currentActionContextSnapshot()
      return localRuntime.actionDispatcher.dispatch(ActionRequest(id: "git.refresh"), context: context)
    }
    assertSuccess(await lateLocalRefresh.value)
    try await local.waitForPausedStatus()
    addTeardownBlock { await local.resumeStatus() }
    let localRequestsBeforeRemoteActions = await local.gitRequests

    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.localCWD, "/repo")
    try await waitUntil {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles.count == 1
    }
    let context = try XCTUnwrap(localRuntime.workspaceGitStore?.model(for: tabID)?.state.resolvedContext)
    XCTAssertEqual(context.repoRoot, localContext.repoRoot)
    XCTAssertEqual(context.snapshot?.workingTree.changedFiles.map(\.path), ["owner.txt"])
    let discoveries = await remote.discoveryPaths
    XCTAssertTrue(discoveries.contains("/repo"))

    terminal.emitMetadata(context.sourcePaneContentID, .workingDirectory("/repo/bare"))
    XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.localCWD, "/repo")
    terminal.emitMetadata(
      context.sourcePaneContentID, .workingDirectory("file://third-host/repo/ignored"))
    XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.localCWD, "/repo")
    terminal.emitMetadata(
      context.sourcePaneContentID, .workingDirectory("kitty-shell-cwd://mini/repo/c#?100%41"))
    XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.localCWD, "/repo/c#?100%41")
    terminal.emitMetadata(
      context.sourcePaneContentID, .workingDirectory("file://mini/repo/owner-subdir"))
    XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.localCWD, "/repo/owner-subdir")
    try await waitUntil {
      git.store.model(for: tabID)?.state.resolvedContext?.localCWD == "/repo/owner-subdir"
    }
    let reportedPaths = await remote.discoveryPaths
    XCTAssertTrue(reportedPaths.contains("/repo/owner-subdir"))

    let dispatcher = localRuntime.actionDispatcher
    assertSuccess(dispatcher.dispatch(
      ActionRequest(id: "git.open_changes", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    let pane = try XCTUnwrap(graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
      .first { $0.kind == .changes })
    _ = git.renderChanges(PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: pane.id, displayIndex: 0, title: "Changes",
      kind: .changes, paneContent: pane, isKeyboardFocused: true))
    try await waitUntil { git.diff.changesDocument(for: pane.id)?.files.first?.hunks != nil }
    let document = try XCTUnwrap(git.diff.changesDocument(for: pane.id))
    XCTAssertEqual(document.files.map(\.displayPath), ["owner.txt"])
    let diff = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
    XCTAssertTrue(diff.contains("only-on-mini"))
    XCTAssertFalse(diff.contains("only-on-viewer"))

    assertSuccess(dispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    try await remote.waitForStageAndLeaseRelease()
    let remoteStages = await remote.stagedPaths
    let localRequests = await local.gitRequests
    let remoteReleases = await remote.leaseReleases
    XCTAssertEqual(remoteStages, ["owner.txt"])
    XCTAssertEqual(remoteReleases, 1)
    XCTAssertEqual(localRequests, localRequestsBeforeRemoteActions)

    await local.resumeStatus()
    try await local.waitForStatusAcknowledgement()
    XCTAssertEqual(
      localRuntime.workspaceGitStore?.model(for: tabID)?.state.resolvedContext?.snapshot?
        .workingTree.changedFiles.map(\.path), ["owner.txt"])
    XCTAssertEqual(
      dispatcher.dispatch(ActionRequest(id: "github.refresh"), context: graph.actionContext()),
      .unavailable(ForwardedWorkspaceGraph.unsupportedAction))

    try await remote.waitForWatch()
    try fixture.applyListing(connected: false)
    XCTAssertNil(localRuntime.workspaceGitStore)
    XCTAssertNil(graph.git)
    XCTAssertEqual(
      dispatcher.dispatch(ActionRequest(id: "git.stage_all"), context: graph.actionContext()),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    try await remote.waitForWatchCancellation()
  }

  func testRemotePaletteRunsCommandsAgainstTheOwnerRepository() async throws {
    let processState = FilesFixtureProcessState()
    addTeardownBlock { @MainActor in processState.restore() }
    let fixture = try await makeLocalGitFixture()
    let viewer = fixture.runtime
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { graph.actionContext().repo?.root == "/repo" }
    let palette = viewer.commandPaletteController
    defer { if palette.isOpen { palette.close() } }

    for id: ActionID in ["git.refresh", "git.open_changes"] {
      assertSuccess(viewer.actionDispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")))
      XCTAssertNil(palette.openedContext?.workspaceTab)
      if id == "git.refresh" {
        // Reopening while the palette owns focus includes the Git panel commands.
        assertSuccess(viewer.actionDispatcher.dispatch(
          ActionRequest(id: "command_palette.open"),
          context: viewer.activeActionContext(focusedWindowID: "main-window")))
      }
      let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == id }, id.rawValue)
      palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
      if let feedback = palette.feedback {
        XCTFail("\(id.rawValue): \(feedback)")
        palette.close()
        continue
      }
      XCTAssertFalse(palette.isOpen)
    }
    XCTAssertTrue(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.contains { $0.kind == .changes }
        == true)
  }

  func testForwardedGitHubInvalidatesOldTargetsAndGatesMissingCapabilities() async throws {
    let methods = ServerGitHubService.listMethods
    let fixture = try await makeLocalGitFixture(githubMethods: methods)
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: graph)
    let oldContext = graph.actionContext()
    let oldTarget = try XCTUnwrap(
      graph.git?.store.currentActionGitHubProjection(context: oldContext)?
        .pullRequestTargetIDs.values.first)
    let open = ActionRequest(id: "github.open_pull_request", payload: ["target_id": .string(oldTarget)])
    let close = ActionRequest(id: "github.close_pull_request", payload: open.payload)
    let actions = ActionDispatcher(registry: graph.actionRegistry)
    XCTAssertEqual(actions.availability(open, context: oldContext), .available)
    XCTAssertNotEqual(actions.availability(close, context: oldContext), .available)
    fixture.servers.activateLocal()
    XCTAssertNotEqual(actions.availability(open, context: oldContext), .available)

    let reattached = try fixture.activateRemote()
    try await waitForPullRequestTarget(in: reattached)
    XCTAssertNotEqual(actions.availability(open, context: reattached.actionContext()), .available)
    let other = try await makeLocalGitFixture(ownerID: "book", githubMethods: methods)
    let second = try other.activateRemote()
    assertSuccess(second.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: second)
    let secondContext = second.actionContext()
    XCTAssertEqual(secondContext.repo?.root, oldContext.repo?.root)
    let secondProjection = try XCTUnwrap(second.git?.store.currentActionGitHubProjection(context: secondContext))
    XCTAssertEqual(secondProjection.repository?.binding.repositoryID.nameWithOwner, "book/fixture")
    XCTAssertNotEqual(
      ActionDispatcher(registry: second.actionRegistry).availability(open, context: secondContext), .available)

    let incomplete = try await makeLocalGitFixture(
      ownerID: "older", githubMethods: methods.subtracting(["github.pr.detail"]))
    let oldOwner = try incomplete.activateRemote()
    XCTAssertFalse(oldOwner.actionRegistry.contains(id: open.id))
    XCTAssertNil(oldOwner.git?.github)
  }

  func testForwardedGitHubDiscardsConfirmationOnDetach() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods.union(ServerGitHubService.journalMethods))
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: graph)
    let context = graph.actionContext()
    let target = try XCTUnwrap(
      graph.git?.store.currentActionGitHubProjection(context: context)?
        .pullRequestTargetIDs.values.first)
    let close = ActionRequest(id: "github.close_pull_request", payload: ["target_id": .string(target)])
    let workflow = try XCTUnwrap(graph.git?.github?.coordinator(for: close.id))
    guard case .requiresConfirmation(let prompt) = await workflow.closePullRequest(
      targetID: target, confirmation: .none)
    else { return XCTFail("Expected a close confirmation") }

    fixture.servers.activateLocal()
    XCTAssertTrue(workflow.pendingConfirmations.isEmpty)
    let focus = fixture.terminal.focusedPaneContentIDs
    let result = try await graph.dispatchAsync(close, context: context, confirmation: .confirmed(prompt.id))
    guard case .unavailable = result else { return XCTFail("Expected the stale confirmation to be rejected") }
    XCTAssertEqual(fixture.terminal.focusedPaneContentIDs, focus)
    let operations = await fixture.remote.githubCloseOperations
    XCTAssertTrue(operations.isEmpty)
  }

  func testGitAndChangesOpenPreviewsUsingOwnerBytes() async throws {
    let processState = FilesFixtureProcessState()
    addTeardownBlock { @MainActor in processState.restore() }
    let fixture = try await makeLocalGitFixture(ownerPreviewText: "preview from owner")
    let local = fixture.runtime
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    let tabID: WorkspaceTabID = "tab-a"
    try await waitUntil {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles
        .contains { $0.path == "owner.txt" } == true
    }

    assertSuccess(graph.dispatch(
      ActionRequest(id: "git.open_changes", payload: ["path": .string("owner.txt")])))
    let changes = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .changes })
    _ = git.renderChanges(PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: changes.id, displayIndex: 0, title: "Changes",
      kind: .changes, paneContent: changes, isKeyboardFocused: true))
    try await waitUntil {
      git.diff.changesNativeActionIdentity(for: changes.id).flatMap {
        git.diff.nativeChangesSupport(identity: $0)
      } != nil
    }
    let identity = try XCTUnwrap(git.diff.changesNativeActionIdentity(for: changes.id))
    let support = try XCTUnwrap(git.diff.nativeChangesSupport(identity: identity))
    XCTAssertTrue(support.provider.allowsOwnerFilePreview)
    XCTAssertFalse(support.provider.allowsViewerFiles)
    XCTAssertNil(support.provider.performFileAction(support.context, "owner.txt", .openPreview))

    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(preview.filePreviewContext?.location.local?.rootPath, "/repo")
    try await waitUntil {
      guard case .text(let contents) = graph.files.previews.model(for: preview.id)?.content else {
        return false
      }
      return contents.text == "preview from owner"
    }

    let repo = try XCTUnwrap(git.store.model(for: tabID)?.state.resolvedContext)
    let sidebar = git.store.sidebarDiffProvider
    XCTAssertTrue(sidebar.allowsOwnerFilePreview)
    XCTAssertFalse(sidebar.allowsViewerFiles)
    XCTAssertNil(sidebar.performFileAction(repo, "owner.txt", .openPreview))
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID, preview.id)
    let viewerReads = await fixture.local.fileRequests
    XCTAssertTrue(viewerReads.isEmpty)
    XCTAssertFalse(local.workspaceTabStore.selectedTab?.paneContents.contains { $0.kind == .filePreview } == true)
  }

  func testSwitchingOwnersLetsRunningAndQueuedLocalMutationsFinish() async throws {
    let fixture = try await makeLocalGitFixture()
    await fixture.local.pauseNextStage()
    addTeardownBlock { await fixture.local.resumeStage() }
    let mutation = GitRepositoryMutationService(
      commandRunner: fixture.runtime.gitCommandRunner,
      operationQueue: fixture.runtime.gitOperationQueue)
    let stage = Task {
      try await mutation.stageAll(repoRoot: "/repo", operationID: GitOperationID("running-stage"))
    }
    try await fixture.local.waitForPausedStage()
    let file = try XCTUnwrap(fixture.files.first)
    let queued = Task {
      try await mutation.stageFile(
        repoRoot: "/repo", file: file, operationID: GitOperationID("queued-stage-file"))
    }
    try await waitUntil { await fixture.runtime.gitOperationQueue.pendingOperations().count == 2 }

    let graph = try fixture.activateRemote()
    try await waitUntil { graph.actionContext().repo?.hasUnstagedChanges == true }
    await fixture.local.resumeStage()
    let runningResult = await stage.result
    let queuedResult = await queued.result
    fixture.servers.activateLocal()
    let stages = await fixture.local.stagedPaths
    let cancels = await fixture.local.commandCancels
    XCTAssertEqual(stages, ["--all", "viewer.txt"])
    XCTAssertEqual(cancels, 0)
    _ = try runningResult.get()
    _ = try queuedResult.get()
    try await waitUntil { fixture.files.first?.stagedState == .modified }
  }

  func testSwitchingToRemoteInvalidatesLocalBranchSheetAndRejectsLatePresentation() async throws {
    let fixture = try await makeLocalGitFixture()
    try await waitUntil {
      fixture.runtime.workspaceGitStore?.model(for: "tab-a")?.state.resolvedContext?
        .snapshot?.branch.currentName == "main"
    }
    let context = fixture.runtime.currentActionContextSnapshot()
    let repositoryID = try XCTUnwrap(context.repo?.repositoryID)
    let request = GitBranchInputModalRequest(
      workflow: .rename(
        repositoryID: repositoryID, currentFullRefName: "refs/heads/main", proposedName: "main"),
      context: context, origin: .panel)
    let coordinator = installGitBranchInputModal(
      runtime: fixture.runtime,
      recorder: DiagnosticLifecycleRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: { _ in })))
    let application = NSApplication.shared
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    defer {
      coordinator.shutdown()
      parent.close()
    }

    let openSheet = Task { await coordinator.present(request, parentWindow: parent) }
    try await waitUntil { parent.attachedSheet != nil }
    let originalSheet = try XCTUnwrap(parent.attachedSheet)
    coordinator.inputForTesting?.stringValue = "renamed"
    _ = try fixture.activateRemote()
    NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: application)
    coordinator.submitForTesting()
    try await waitUntil {
      parent.attachedSheet == nil || coordinator.feedbackForTesting?.isHidden == false
    }
    coordinator.cancelForTesting()
    let openOutcome = await openSheet.value
    XCTAssertEqual(openOutcome, .invalidated)

    // The captured request can reach present after the scheduler yields.
    var lateOutcome: GitBranchInputModalOutcome?
    let latePresentation = Task {
      lateOutcome = await coordinator.present(request, parentWindow: parent)
    }
    try await waitUntil { lateOutcome != nil || parent.attachedSheet != nil }
    coordinator.cancelForTesting()
    await latePresentation.value
    XCTAssertEqual(lateOutcome, .invalidated)
    XCTAssertTrue(coordinator.windowForTesting === originalSheet)

    let localRenames = await fixture.local.renamedBranches
    let remoteRenames = await fixture.remote.renamedBranches
    XCTAssertEqual(localRenames, [])
    XCTAssertEqual(remoteRenames, [])
  }

  func testLocalWatchRefreshesMainPanelAfterImmediateRoundTrip() async throws {
    let fixture = try await makeLocalGitFixture()
    _ = try fixture.activateRemote()
    fixture.servers.activateLocal()
    await fixture.local.changeFile(to: "after-round-trip.txt")
    try await waitUntil {
      fixture.runtime.workspaceGitStore?.model(for: "tab-a")?.state.resolvedContext?
        .snapshot?.workingTree.changedFiles.map(\.path) == ["after-round-trip.txt"]
    }
  }

  func testOlderOwnerWithoutGitRejectsStageAll() async throws {
    let fixture = try await makeLocalGitFixture(ownerAdvertisesGit: false)
    let graph = try fixture.activateRemote()
    let localBefore = await fixture.local.gitRequests
    XCTAssertEqual(
      fixture.runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_all"), context: graph.actionContext()),
      .unavailable(ForwardedWorkspaceGraph.gitUnavailable))
    let localAfter = await fixture.local.gitRequests
    let remoteRequests = await fixture.remote.gitRequests
    XCTAssertEqual(localAfter, localBefore)
    XCTAssertEqual(remoteRequests, 0)
  }

  func testFailedForwardedStashDoesNotAppendViewerActivity() async throws {
    let fixture = try await makeLocalGitFixture()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { graph.actionContext().repo?.hasUnstagedChanges == true }
    let viewerActivity = fixture.runtime.activityEventStore
    let initialEvents = try viewerActivity.recent(limit: 50)
    let request = ActionRequest(id: "git.create_stash", payload: ["target": .string("tracked")])
    var outcome: ActionDispatchResult?
    dispatchCapturedGitPanelAction(
      request, context: graph.actionContext(), runtime: fixture.runtime,
      tracing: appActionTraceContext(runtime: fixture.runtime, recorder: AppLifecycleLogger.shared),
      completion: { outcome = $0 })
    try await waitUntil { outcome != nil }
    guard case .failed = outcome else {
      return XCTFail("Expected the owner's stash command to fail, got \(String(describing: outcome))")
    }
    let ownerStashes = await fixture.remote.stashAttempts
    let viewerStashes = await fixture.local.stashAttempts
    XCTAssertEqual(ownerStashes, 1)
    XCTAssertEqual(viewerStashes, 0)
    XCTAssertEqual(try viewerActivity.recent(limit: 50), initialEvents)
  }
}

@MainActor
final class ForwardedPaletteActionsTests: ForwardedGitWorkspaceTestCase {
  func testForwardedGitHubPaletteAndTypedCloseUseThePinnedOwner() async throws {
    let lines = OSAllocatedUnfairLock(initialState: [String]())
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods.union(ServerGitHubService.journalMethods),
      runtimeTrace: RuntimeTraceRecorder(lineSink: { line in lines.withLock { $0.append(line) } }))
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let store = try XCTUnwrap(graph.git?.store)
    let callsBefore = await fixture.local.githubRequests
    try await waitForPullRequestTarget(in: graph)
    var opened: [URL] = []
    graph.openGitHubURL = { opened.append($0); return true }
    let viewer = fixture.runtime
    let palette = viewer.commandPaletteController
    defer { if palette.isOpen { palette.close() } }
    assertSuccess(viewer.actionDispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: viewer.activeActionContext(focusedWindowID: "main-window")))
    palette.updateQuery("Owner pull request")
    XCTAssertEqual(palette.selectedRow?.actionID, "github.open_pull_request")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(lines.withLock { values in
      values.contains {
        $0.contains("\"search.phase\":\"github\"")
          && $0.contains("\"search.result\":\"published\"")
      }
    })
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.actionID, "github.open_pull_request")
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/mini/fixture/pull/7"])
    try await waitForPullRequestTarget(in: graph)
    let projection = try XCTUnwrap(store.currentActionGitHubProjection(context: graph.actionContext()))
    let repository = try XCTUnwrap(projection.repository)
    XCTAssertNil(repository.lists[repository.selectedList]?.value?.first?.author?.avatarURL)

    let id = try XCTUnwrap(projection.pullRequestTargetIDs.values.first)
    let request = ActionRequest(id: "github.close_pull_request", payload: ["target_id": .string(id)])
    let workflow = try XCTUnwrap(graph.git?.github?.coordinator(for: request.id))
    let context = graph.actionContext()
    let dispatcher = ActionDispatcher(registry: graph.actionRegistry)
    XCTAssertEqual(dispatcher.availability(request, context: context), .available)
    let promptResult = await workflow.closePullRequest(targetID: id, confirmation: .none)
    guard case .requiresConfirmation(let prompt) = promptResult else {
      return XCTFail("Expected close confirmation, got \(promptResult)")
    }
    let result = try await graph.dispatchAsync(request, context: context, confirmation: .confirmed(prompt.id))
    assertSuccess(result)
    let localCalls = await fixture.local.githubRequests
    let ownerCloses = await fixture.remote.githubCloseOperations
    XCTAssertEqual(localCalls, callsBefore)
    XCTAssertEqual(ownerCloses.count, 1)
  }
}

@MainActor
class ForwardedGitWorkspaceTestCase: XCTestCase {
  @MainActor
  fileprivate struct LocalGitFixture {
    let runtime: IbudoRuntime
    let local: GitOwnerFixture
    let remote: GitOwnerFixture
    let owner: ServerIdentity
    let viewer: ServerIdentity
    let terminal: RecordingClosePolicyTerminalRuntimeAdapter
    let serverRow = UUID()

    func applyListing(connected: Bool = true) throws {
      var row: [String: Any] = [
        "id": serverRow.uuidString, "profileID": serverRow.uuidString, "displayName": "Mini",
        "installationID": owner.serverID, "status": connected ? "connected" : "offline",
      ]
      if connected { row["endpoint"] = ["socketPath": "/fixture/remote.sock", "epoch": owner.epoch] }
      let data = try JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3], "servers": [row],
      ])
      servers.apply(try JSONDecoder().decode(RemoteServersSnapshot.self, from: data), identity: viewer)
    }

    var servers: RemoteServersRuntime { runtime.remoteServers }

    var files: [GitChangedFile] {
      runtime.gitFocusedRepoRuntimeStore.model(for: "tab-a")?.state.resolvedContext?
        .snapshot?.workingTree.changedFiles ?? []
    }

    func activateRemote() throws -> ForwardedWorkspaceGraph {
      let result = servers.dispatchSwitcherAction(
        .select(ServerResourceReference(serverID: owner.serverID, resourceID: "base")),
        confirmation: .none)
      guard case .succeeded = result else { throw ServerServiceError.unsupported }
      return try XCTUnwrap(servers.activeGraph)
    }
  }

  fileprivate func makeLocalGitFixture(
    ownerAdvertisesGit: Bool = true, ownerPreviewText: String? = nil, ownerReportsDirectory: Bool = false,
    ownerID: String = "mini", githubMethods: Set<String> = [], runtimeTrace: RuntimeTraceRecorder? = nil
  ) async throws -> LocalGitFixture {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = ServerIdentity(serverID: ownerID, epoch: "owner-process")
    let viewer = ServerIdentity(serverID: "viewer", epoch: "viewer-process")
    let session = SessionPersistenceTransport(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("git")]
        + (ownerReportsDirectory ? [.mutation("directory")] : [])
        + (ownerPreviewText == nil ? [] : [.mutation("preview")]),
      identity: owner)
    let remote = GitOwnerFixture(
      identity: owner, file: "owner.txt", session: session, advertisesGit: ownerAdvertisesGit,
      previewText: ownerPreviewText, githubMethods: githubMethods)
    let local = GitOwnerFixture(identity: viewer, file: "viewer.txt")
    let client = ServerServiceClient(transport: local)
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: database, runtimeTraceRecorder: runtimeTrace,
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: rows, restoreOnStartup: .lastSession),
      defaultTerminalCWD: "/repo",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let servers = RemoteServersRuntime(client: client) { _, epoch in
      let handshake = try await ServerServiceClient(transport: remote).handshake()
      let loaded = try await ServerSessionService.loadForwarded(
        client: .init(transport: remote), handshake: handshake, expectedEpoch: epoch)
      return (handshake, loaded.service, loaded.layout)
    }
    runtime.remoteServers = servers
    addTeardownBlock { @MainActor in
      servers.activateLocal()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    let terminal = RecordingClosePolicyTerminalRuntimeAdapter()
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    servers.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      viewerDatabase: database, adapter: { _ in terminal })
    let fixture = LocalGitFixture(
      runtime: runtime, local: local, remote: remote, owner: owner, viewer: viewer, terminal: terminal)
    try fixture.applyListing()
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    assertSuccess(runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"), context: runtime.currentActionContextSnapshot()))
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitUntil { fixture.files.map(\.path) == ["viewer.txt"] }
    try await local.waitForWatch()
    return fixture
  }

  fileprivate func waitForPullRequestTarget(in graph: ForwardedWorkspaceGraph) async throws {
    let dispatcher = ActionDispatcher(registry: graph.actionRegistry)
    try await waitUntil {
      let context = graph.actionContext()
      guard context.repo?.hasUnstagedChanges == true,
        let id = graph.git?.store.currentActionGitHubProjection(context: context)?.pullRequestTargetIDs.values.first
      else { return false }
      return dispatcher.availability(
        ActionRequest(id: "github.open_pull_request", payload: ["target_id": .string(id)]),
        context: context) == .available
    }
  }

  fileprivate func waitUntil(_ predicate: () async -> Bool) async throws {
    for _ in 0..<200 {
      if await predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ServerServiceError.timeout
  }
  fileprivate func assertSuccess(_ result: ActionDispatchResult) {
    guard case .succeeded = result else { return XCTFail("Action failed: \(result)") }
  }
}
