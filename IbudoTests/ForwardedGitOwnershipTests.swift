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
    try await forceBackgroundRefresh(on: local)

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
    let paneKey = context.sourcePaneContentID.rawValue
    for path in ["/repo/c#?100%41", "/repo/owner-subdir"] {
      let meta = try JSONDecoder().decode(
        ServerSessionService.TerminalMetadata.self, from: Data("{\"cwd\":\"\(path)\"}".utf8))
      graph.terminalMetadata.applyServerMetadata(.init(terminal: [paneKey: meta]))
      XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.localCWD, path)
    }
    try await waitUntil {
      git.store.model(for: tabID)?.state.resolvedContext?.localCWD == "/repo/owner-subdir"
    }
    let reportedPaths = await remote.discoveryPaths
    XCTAssertTrue(reportedPaths.contains("/repo/owner-subdir"))

    let dispatcher = localRuntime.actionDispatcher
    assertSuccess(dispatcher.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    let pane = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = git.renderDiff(PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: pane.id, displayIndex: 0, title: "Changes",
      kind: .diff, paneContent: pane, isKeyboardFocused: true))
    try await waitUntil { git.diff.diffDocument(for: pane.id)?.files.first?.hunks != nil }
    let document = try XCTUnwrap(git.diff.diffDocument(for: pane.id))
    XCTAssertEqual(document.files.map(\.displayPath), ["owner.txt"])
    let diff = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
    XCTAssertTrue(diff.contains("only-on-mini"))
    XCTAssertFalse(diff.contains("only-on-viewer"))

    assertSuccess(dispatcher.dispatch(
      ActionRequest(id: "git.stage_file", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    try await remote.waitForStageAndLeaseRelease()
    let remoteStages = await remote.stagedPaths
    let localMutations = await local.mutatingGitCommands
    let remoteReleases = await remote.leaseReleases
    XCTAssertEqual(remoteStages, ["owner.txt"])
    XCTAssertEqual(remoteReleases, 1)
    XCTAssertEqual(localMutations, [])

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
    XCTAssertNotNil(graph.git)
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
    let refusals = PaletteRefusals(palette)
    defer { if palette.isOpen { palette.close() } }

    for id: ActionID in ["git.refresh", "git.open_diff_pane"] {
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
      if let feedback = refusals.last {
        XCTFail("\(id.rawValue): \(feedback)")
        palette.close()
        continue
      }
      XCTAssertFalse(palette.isOpen)
    }
    _ = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
  }

  func testRemotePaletteRemotesScopeListsTheOwnersRemotes() async throws {
    let fixture = try await makeLocalGitFixture()
    await fixture.remote.publishTrackingBranch()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { graph.actionContext().repo?.root == "/repo" }
    let viewer = fixture.runtime
    let palette = viewer.commandPaletteController
    defer { if palette.isOpen { palette.close() } }

    assertSuccess(viewer.actionDispatcher.dispatch(
      ActionRequest(id: "palette.scope.remotes"),
      context: viewer.activeActionContext(focusedWindowID: "main-window")))
    XCTAssertEqual(palette.activeScope?.id, "remotes")
    try await waitUntil { palette.flatRows.contains { $0.kind == .gitRemote } }
    XCTAssertEqual(palette.flatRows.map(\.title), ["origin"])
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, "git.fetch")
    XCTAssertEqual(palette.flatRows.first?.primaryAction.payload, ["remote": .string("origin")])
  }

  func testRemotePaletteCancellingAConfirmationReleasesItOnTheOwnerStore() async throws {
    let fixture = try await makeLocalGitFixture()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { graph.actionContext().repo?.root == "/repo" }
    let context = graph.actionContext()
    let store = try XCTUnwrap(graph.git?.store)
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let service = GitStashMutationService(
      commandRunner: RecordingStashCommandRunner(),
      operationQueue: GitOperationQueue(repositoryStore: GitRepositoryStore()),
      objectResolver: FixedStashObjectResolver(objectID: objectID))
    // A drop the owner asked the viewer to confirm; the palette's "no" has to reach this store.
    store.issuedStashConfirmations["drop-1"] = GitFocusedRepoIssuedStashConfirmation(
      service: service, action: .drop,
      target: GitFocusedRepoStashActionTarget(
        id: "stash-0", repositoryID: GitRepositoryID(root: "/repo"),
        workspaceTabID: try XCTUnwrap(context.workspaceTab?.id), contextGeneration: 0,
        presentationGeneration: 0,
        entry: GitStashEntry(ref: "stash@{0}", index: 0, objectID: objectID, subject: "WIP")))
    XCTAssertEqual(store.issuedStashConfirmationCount, 1)

    fixture.runtime.commandPaletteController.cancelDynamicConfirmation(
      ActionConfirmationPrompt(id: "drop-1", title: "Drop Stash", message: "", destructive: true),
      ActionRequest(id: "git.drop_stash"), context)
    try await waitUntil { store.issuedStashConfirmationCount == 0 }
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
    XCTAssertEqual(
      actions.availability(close, context: oldContext),
      .unavailable(
        ActionUnavailable(
          reason: "Not supported by the remote server.",
          diagnosticCode: "remote_workspace_update_required")))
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

  func testForwardedAuthorAvatarsRouteThroughOwnerBackend() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods.union(ServerGitHubService.journalMethods))
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: graph)
    let repositoryID = try XCTUnwrap(graph.actionContext().repo?.repositoryID)

    guard case .forwarded(let backend, let service) = await fixture.runtime.gitHubReadRoute(for: repositoryID)
    else { return XCTFail("Forwarded workspaces must fetch avatars through the owner") }
    XCTAssertNotNil(backend.server)
    XCTAssertNotNil(backend.forwardedGitHub, "Forwarded avatars route through typed owner RPCs")
    XCTAssertTrue(
      service !== fixture.runtime.gitAuthorAvatarService,
      "Forwarded workspaces must use an isolated avatar service so same-path repos never mix caches")

    fixture.servers.activateLocal()
    if case .forwarded = await fixture.runtime.gitHubReadRoute(for: repositoryID) {
      XCTFail("A stale owner must not serve avatars after switching back to local")
    }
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

  func testForwardedRecoveryStopsWaitingWhenTheViewerDetaches() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods.union(ServerGitHubService.journalMethods))
    await fixture.remote.seedRecovery()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: graph)
    let target = try XCTUnwrap(graph.git?.store.currentActionGitHubProjection(context: graph.actionContext())?
      .repositoryTargetID)
    var result: ActionDispatchResult?
    let refresh = Task {
      result = try await graph.dispatchAsync(
        ActionRequest(id: "github.refresh_pull_requests", payload: ["target_id": .string(target)]))
    }
    try await waitUntil { await fixture.remote.recoveryRunning }
    fixture.servers.activateLocal()
    do {
      try await waitUntil { result != nil }
    } catch {
      await fixture.remote.finishRecovery()
      _ = try? await refresh.value
      throw error
    }
    try await refresh.value
    let stillRunning = await fixture.remote.recoveryRunning
    XCTAssertTrue(stillRunning)
  }

  func testForwardedRecoveryHintRequiresBothMethodsAndRefreshStillWorks() async throws {
    let listing = "github.mutation.listUnfinished"
    let recover = "github.mutation.recover"
    let capabilitySets: [Set<String>] = [[listing], [recover], [listing, recover]]
    for capabilities in capabilitySets {
      let fixture = try await makeLocalGitFixture(
        githubMethods: ServerGitHubService.listMethods.union(capabilities))
      await fixture.remote.seedRecovery()
      let graph = try fixture.activateRemote()
      assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
      try await waitForPullRequestTarget(in: graph)
      let tab = graph.workspaceStore.selectedTabStore.selectedTabID
      let model = try XCTUnwrap(graph.git?.store.model(for: tab))
      let panel = GitPanelPullRequestModel(
        projection: nativeGitHubPullRequestsProjection(model), isAttached: true)
      let supportsRecovery = capabilities.contains(listing) && capabilities.contains(recover)
      XCTAssertEqual(panel.offersRecovery, supportsRecovery)
      XCTAssertEqual(panel.operationMessage?.contains("Sync to recover") == true, supportsRecovery)
      let request = try XCTUnwrap(panel.syncRequest)
      if !supportsRecovery {
        let before = await fixture.remote.githubRequests.filter { $0 == "github.pr.list" }.count
        assertSuccess(try await graph.dispatchAsync(request))
        let calls = await fixture.remote.githubRequests
        XCTAssertGreaterThan(calls.filter { $0 == "github.pr.list" }.count, before)
        XCTAssertFalse(calls.contains(recover))
      }
      fixture.servers.activateLocal()
    }
  }

  func testForwardedGitHubCacheSeparatesIdenticalRepositoryKeysInOneClientDatabase() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let first = try await makeLocalGitFixture(ownerID: "book", clientDatabase: database)
    let second = try await makeLocalGitFixture(ownerID: "mini", clientDatabase: database)
    let firstCache = try XCTUnwrap(first.activateRemote().githubPersistence)
    let secondCache = try XCTUnwrap(second.activateRemote().githubPersistence)
    let checkout = GitRepositoryID(serverCanonicalRoot: "/repo")
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "shared/repo")
    let url = try XCTUnwrap(URL(string: "https://github.com/shared/repo"))
    let firstMetadata = try GitHubRepositoryMetadata(repositoryID: repository, url: url, defaultBranch: "first")
    let secondMetadata = try GitHubRepositoryMetadata(repositoryID: repository, url: url, defaultBranch: "second")
    try await firstCache.saveRepository(checkout, firstMetadata)
    let crossRead = try await secondCache.loadRepository(checkout, repository)
    XCTAssertNil(crossRead)
    try await secondCache.saveRepository(checkout, secondMetadata)
    let fromFirst = try await firstCache.loadRepository(checkout, repository)
    let fromSecond = try await secondCache.loadRepository(checkout, repository)
    XCTAssertEqual(fromFirst?.value, firstMetadata)
    XCTAssertEqual(fromSecond?.value, secondMetadata)
  }

  func testForwardedDiffCommentCapturesAndRevealsThroughOwnerGit() async throws {
    let fixture = try await makeLocalGitFixture(viewerFile: "owner.txt")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    let tabID: WorkspaceTabID = "tab-a"
    try await waitUntil {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles
        .contains { $0.path == "owner.txt" } == true
    }
    let repo = try XCTUnwrap(git.store.model(for: tabID)?.state.resolvedContext)
    let sidebar = git.store.sidebarDiffProvider
    let path = try XCTUnwrap(RepositoryRelativePath(rawValue: "owner.txt"))
    let file = try await sidebar.file(repo, path, .unstaged)
    let line = try XCTUnwrap(file.hunks?.flatMap(\.lines).first { $0.kind == .addition })
    let anchor = DiffSelectionAnchor(
      start: .init(fileID: file.fileID, lineID: line.lineID, side: .new, offset: 0),
      end: .init(fileID: file.fileID, lineID: line.lineID, side: .new, offset: line.content.utf16.count))
    let session = try XCTUnwrap(sidebar.commentSession(repo, file, 3))
    let added = await session.mutate(.add(anchor, "Review owner diff"))
    XCTAssertEqual(added, .updated)
    let ownerComments = await fixture.remote.composerAdds
    let comment = try XCTUnwrap(ownerComments.first).sourceComment()
    XCTAssertEqual(comment.location, .ownerFile(try LocalFileLocation(path: "/repo/owner.txt", rootPath: "/repo")))
    XCTAssertEqual(comment.selectedText, "only-on-\(fixture.owner.serverID)")
    let store = graph.workspaceStore.selectedTabStore
    _ = store.addComposerSourceComment(comment, for: tabID)
    let edited = await session.mutate(.update(comment.id, "Edited owner review"))
    XCTAssertEqual(edited, .updated)
    let ownerUpdates = await fixture.remote.composerUpdates
    XCTAssertEqual(ownerUpdates, [[comment.id.rawValue, "Edited owner review"]])
    let viewerUpdates = await fixture.local.composerUpdates
    XCTAssertTrue(viewerUpdates.isEmpty)
    XCTAssertEqual(store.selectedTabComposerState?.composerDraft.sourceComments.first?.commentText, "Review owner diff")
    try await forceBackgroundRefresh(on: fixture.local)
    let viewerDiffsBeforeReveal = await fixture.local.patchDiffCount
    let ownerCallsBeforeReveal = await fixture.remote.gitRequests
    XCTAssertEqual(graph.openComposerSourceComment(comment.id, tabID: tabID), .updated)
    let changes = try await awaitDiffPane(in: store)
    XCTAssertEqual(changes.diffContext?.selectedFile, "owner.txt")
    _ = git.renderDiff(.init(
      workspaceTabID: tabID, paneContentID: changes.id, displayIndex: 0, title: "Changes",
      kind: .diff, paneContent: changes, isKeyboardFocused: true))
    try await waitUntil { await fixture.remote.gitRequests > ownerCallsBeforeReveal }
    let viewerDiffsAfterReveal = await fixture.local.patchDiffCount
    let viewerComments = await fixture.local.composerAdds
    XCTAssertEqual(viewerDiffsAfterReveal, viewerDiffsBeforeReveal)
    XCTAssertTrue(viewerComments.isEmpty)

    fixture.servers.activateLocal()
    let stale = await session.mutate(.add(anchor, "Stale"))
    XCTAssertEqual(stale, .stalePreview)
    XCTAssertNotEqual(graph.openComposerSourceComment(comment.id, tabID: tabID), .updated)
    let finalOwnerComments = await fixture.remote.composerAdds
    XCTAssertEqual(finalOwnerComments.count, 1)
  }

  func testGitAndChangesOpenPreviewsUsingOwnerBytes() async throws {
    let processState = FilesFixtureProcessState()
    addTeardownBlock { @MainActor in processState.restore() }
    let fixture = try await makeLocalGitFixture(ownerPreviewText: "preview from owner")
    let local = fixture.runtime
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let paneServer = graph.standInPaneCreateServer()
    let git = try XCTUnwrap(graph.git)
    let tabID: WorkspaceTabID = "tab-a"
    try await waitUntil {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles
        .contains { $0.path == "owner.txt" } == true
    }

    assertSuccess(graph.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("owner.txt")])))
    let changes = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    _ = git.renderDiff(PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: changes.id, displayIndex: 0, title: "Changes",
      kind: .diff, paneContent: changes, isKeyboardFocused: true))
    try await waitUntil {
      git.diff.diffNativeActionIdentity(for: changes.id).flatMap {
        git.diff.nativeDiffSupport(identity: $0)
      } != nil
    }
    let identity = try XCTUnwrap(git.diff.diffNativeActionIdentity(for: changes.id))
    let support = try XCTUnwrap(git.diff.nativeDiffSupport(identity: identity))
    XCTAssertTrue(support.provider.allowsOwnerFilePreview)
    XCTAssertFalse(support.provider.allowsViewerFiles)
    XCTAssertNil(support.provider.performFileAction(support.context, "owner.txt", .openPreview))

    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    XCTAssertEqual(preview.filePreviewContext?.location.local?.rootPath, "/repo")
    XCTAssertEqual(paneServer.received.count, 1)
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
    try await waitUntil {
      paneServer.received.count == 2
        && graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID == preview.id
    }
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
    try await forceBackgroundRefresh(on: fixture.local)
    XCTAssertEqual(
      fixture.runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.stage_all"), context: graph.actionContext()),
      .unavailable(ForwardedWorkspaceGraph.gitUnavailable))
    let localMutations = await fixture.local.mutatingGitCommands
    let remoteMutations = await fixture.remote.mutatingGitCommands
    let remoteRequests = await fixture.remote.gitRequests
    XCTAssertEqual(localMutations, [])
    XCTAssertEqual(remoteMutations, [])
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
  func testForwardedCreateUsesTypedOwnerReadsBeforeBegin() async throws {
    try await verifyForwardedCreate(remoteURL: "git@github.com:mini/fixture.git")
  }

  func testForwardedCreateValidatesAnSSHAliasWithTheOwner() async throws {
    try await verifyForwardedCreate(remoteURL: "git@github-work:mini/fixture.git")
  }

  private func verifyForwardedCreate(remoteURL: String) async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods
        .union(ServerGitHubService.journalMethods).union(["github.pr.createMetadata"]))
    await fixture.remote.configureCreateRemote(remoteURL)
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForPullRequestTarget(in: graph)
    let context = graph.actionContext()
    let store = try XCTUnwrap(graph.git?.store)
    let projection = try XCTUnwrap(store.currentActionGitHubProjection(context: context))
    let target = try XCTUnwrap(projection.repositoryTargetID)
    let binding = try XCTUnwrap(projection.repository?.binding)
    let workflow = try XCTUnwrap(graph.git?.github?.coordinator(for: "github.create_pull_request"))
    let production = try XCTUnwrap(workflow.executorReference.executor as? GitHubProductionWorkflowCoordinator)
    let authority = GitHubWorkflowCoordinator.WorkflowAuthority(
      binding: binding, currentQuery: nil, pullRequest: nil, createCapability: nil)
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let head = GitHubCreateBranchChoice(
      fullRefName: "refs/heads/topic", refName: "topic", displayName: "topic", kind: .local,
      objectID: objectID, remoteName: nil, repositoryID: nil, upstreamFullRefName: nil)
    let input = try GitHubCreatePolicyInput(
      localRepositoryID: binding.localRepositoryID, contextGeneration: binding.contextGeneration,
      localFullRef: head.fullRefName, localHeadObjectID: objectID, baseRepositoryID: binding.repositoryID,
      baseRefName: "main", headRepositoryID: binding.repositoryID, headFullRef: head.fullRefName,
      existingPullRequest: false, upstream: .init(
        remoteName: "origin", repositoryID: binding.repositoryID, remoteTrackingFullRef: "refs/remotes/origin/topic",
        objectID: objectID, ahead: 0, behind: 0), selectedRemote: nil)
    let live = try GitHubCreateHeadObservation(
      repositoryID: binding.repositoryID, fullRef: head.fullRefName, objectID: objectID,
      ownerKind: .user, ownerLogin: "mini")
    let policy = GitHubCreateService(
      executor: production.executor, gitRunner: production.gitRunner, operationQueue: production.operationQueue,
      operationCoordinator: production.operationCoordinator, observeLocal: { input }, observeHead: { _, _ in live },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    guard case .authorized(let authorization) = policy.authorize(input, liveHead: live) else {
      return XCTFail("Expected the fixture form to authorize")
    }
    let capture = GitHubCreateLocalCapture(
      repositoryID: binding.localRepositoryID, contextGeneration: binding.contextGeneration,
      baseRepositoryID: binding.repositoryID, baseRefName: "main", headRepositoryID: binding.repositoryID,
      headFullRef: head.fullRefName, existingPullRequest: false, selectedRemoteName: "origin",
      sourceFullRef: head.fullRefName)
    let form = GitHubCreatePullRequestFormValue(
      title: "Typed create", body: "", baseRefName: "main", draft: false, remoteName: "origin", headBranch: head)
    production.modalCoordinator.createFormValues["create"] = form
    production.createSessions["create"] = .init(
      targetID: target, authority: authority,
      choices: .init(heads: [head], bases: [], selectedHeadFullRef: head.fullRefName, selectedBaseFullRef: nil),
      remoteRepositories: ["origin": binding.repositoryID],
      validation: .init(form: form, capture: capture, authorization: authorization))
    let result = await production.submitCreate(.init(
      targetID: target, authority: authority, formID: "create", confirmationID: nil,
      authorization: nil, operationID: "fixture-create", publishOperationState: {}))
    XCTAssertEqual(result.outcome, .applied)
    let operations = await fixture.remote.githubCreateOperations
    XCTAssertEqual(operations, ["fixture-create"])
    let methods = await fixture.remote.githubRequests
    XCTAssertTrue(methods.contains("github.pr.head"))
    XCTAssertFalse(methods.contains("github.http"))
  }

  func testForwardedPaletteUsesOwnerGitBranches() async throws {
    let fixture = try await makeLocalGitFixture()
    await fixture.remote.setPaletteBranch("owner-topic")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    try await waitUntil {
      git.store.model(for: "tab-a")?.repositoryModel?.currentSnapshot.branches.contains {
        $0.displayName == "owner-topic"
      } == true
    }
    let palette = fixture.runtime.commandPaletteController
    defer { palette.close() }
    palette.open(context: graph.actionContext())
    palette.updateQuery("owner-topic")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.contains { $0.kind == .gitBranch && $0.title == "owner-topic" })
  }

  func testForwardedBranchesScopeListsOwnerBranchesBeforeAnyQuery() async throws {
    let fixture = try await makeLocalGitFixture()
    await fixture.remote.setPaletteBranch("owner-topic")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    try await waitUntil {
      git.store.model(for: "tab-a")?.repositoryModel?.currentSnapshot.branches.contains {
        $0.displayName == "owner-topic"
      } == true
    }
    let viewer = fixture.runtime
    let palette = viewer.commandPaletteController
    defer { palette.close() }

    assertSuccess(viewer.actionDispatcher.dispatch(
      ActionRequest(id: "palette.scope.branches"),
      context: viewer.activeActionContext(focusedWindowID: "main-window")))
    XCTAssertEqual(palette.activeScope?.id, "branches")
    XCTAssertTrue(palette.query.isEmpty)
    try await waitUntil {
      palette.flatRows.contains { $0.kind == .gitBranch && $0.title == "owner-topic" }
    }
  }

  func testFreshOwnerPaletteShowsCurrentPullRequestWithoutSync() async throws {
    let owner = GitOwnerFixture(
      identity: .init(serverID: "owner", epoch: "owner-epoch"), file: "owner.txt")
    await owner.publishTrackingBranch()
    let client = ServerServiceClient(transport: owner)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(), activityEventStore: InMemoryActivityEventSink(), defaultTerminalCWD: "/repo",
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    addTeardownBlock { @MainActor in await runtime.gitRuntimeCoordinator.stopRefreshRuntime() }
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let summary = try RuntimeLaunchBootstrapGitHubTests.pullRequest(
      repositoryID: repository, headRefName: "topic")
    let reads = GitHubRepositoryStore(readers: GitHubRepositoryReaders(
      metadata: { _ in try GitHubRepositoryMetadata(
        repositoryID: repository, url: URL(string: "https://github.com/owner/repository")!,
        defaultBranch: "main") },
      current: { _ in summary }, list: { _ in [] }))
    let operations = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    runtime.gitHubWorkflowCoordinator = GitHubWorkflowCoordinator(
      repositoryStore: reads, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations, restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore, traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in try GitHubResolvedRepository(
        id: repository, url: URL(string: "https://github.com/owner/repository")!,
        defaultBranch: "main", allowedMergeMethods: [.mergeCommit], defaultMergeMethod: .mergeCommit) },
      resolvePublishedHead: { _, upstream in try GitHubHeadRefIdentity(
        repositoryID: repository, fullRef: upstream.headFullRef, objectID: upstream.remoteTrackingObjectID) },
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: { GitHubBrowserHandoff(
        destination: .systemBrowser, externalOpen: { _ in .accepted }, embeddedOpen: { _, _ in true }) })
    runtime.restoreSelectedSessionFocus()
    assertSuccess(runtime.actionDispatcher.dispatch(
      .init(id: "workspace_tab.toggle_git_sidebar"), context: runtime.currentActionContextSnapshot()))
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContextSnapshot().activePanelMode, .git)
    let palette = runtime.commandPaletteController
    defer { palette.close() }
    palette.open(context: runtime.currentActionContextSnapshot())
    palette.updateQuery("Open Current Pull Request")
    do {
      try await waitUntil { palette.flatRows.contains { $0.title == "Open Current Pull Request" } }
    } catch {
      let context = runtime.currentActionContextSnapshot()
      let target = runtime.gitFocusedRepoRuntimeStore.currentActionGitHubProjection(context: context)?
        .currentPullRequestTargetID
      XCTFail("Missing current PR row. Target: \(target ?? "none"), focus: \(String(describing: palette.openedCapturedOwner))")
    }
  }

  func testForwardedPaletteOpensCurrentPullRequestFromOwner() async throws {
    let fixture = try await makeLocalGitFixture(githubMethods: ServerGitHubService.listMethods)
    await fixture.remote.publishTrackingBranch()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil {
      graph.git?.store.currentActionGitHubProjection(context: graph.actionContext())?
        .currentPullRequestTargetID != nil
    }
    let palette = fixture.runtime.commandPaletteController
    defer { palette.close() }
    var opened: [URL] = []
    graph.openGitHubURL = { opened.append($0); return true }
    palette.open(context: graph.actionContext())
    palette.updateQuery("Open Current Pull Request")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.flatRows.firstIndex { $0.title == "Open Current Pull Request" })
    palette.runRow(at: row, renderedRowID: palette.flatRows[row].id)
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/mini/fixture/pull/7"])
    let calls = await fixture.remote.githubRequests
    XCTAssertTrue(calls.contains("github.pr.current"))
  }

  func testForwardedGitHubPaletteAndTypedCloseUseThePinnedOwner() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods.union(ServerGitHubService.journalMethods))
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
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.actionID, "github.open_pull_request")
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/mini/fixture/pull/7"])
    try await waitForPullRequestTarget(in: graph)
    let projection = try XCTUnwrap(store.currentActionGitHubProjection(context: graph.actionContext()))
    let repository = try XCTUnwrap(projection.repository)
    XCTAssertEqual(
      repository.lists[repository.selectedList]?.value?.first?.author?.avatarURL?.absoluteString,
      "https://avatars.githubusercontent.com/u/1")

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
  struct LocalGitFixture {
    let runtime: IbudoRuntime
    let local: GitOwnerFixture
    let remote: GitOwnerFixture
    let owner: ServerIdentity
    let viewer: ServerIdentity
    let terminal: RecordingClosePolicyTerminalRuntimeAdapter
    let serverRow = UUID()

    func applyListing(connected: Bool = true, epoch: String? = nil) throws {
      var row: [String: Any] = [
        "id": serverRow.uuidString, "profileID": serverRow.uuidString, "displayName": "Mini",
        "installationID": owner.serverID, "status": connected ? "connected" : "offline",
      ]
      if connected {
        row["endpoint"] = ["socketPath": "/fixture/remote.sock", "epoch": epoch ?? owner.epoch]
      }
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
      let graph = try XCTUnwrap(servers.activeGraph)
      graph.serveDiffOpens()
      return graph
    }
  }

  func makeLocalGitFixture(
    ownerAdvertisesGit: Bool = true, ownerPreviewText: String? = nil, ownerReportsDirectory: Bool = false,
    ownerID: String = "mini", githubMethods: Set<String> = [], runtimeTrace: RuntimeTraceRecorder? = nil,
    clientDatabase: AppDatabase? = nil, viewerFile: String = "viewer.txt"
  ) async throws -> LocalGitFixture {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = ServerIdentity(serverID: ownerID, epoch: "owner-process")
    let viewer = ServerIdentity(serverID: "viewer", epoch: "viewer-process")
    let session = SessionPersistenceTransport(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("git")]
        + (ownerReportsDirectory ? [.mutation("directory")] : [])
        + (ownerPreviewText == nil ? [] : [.mutation("preview-metadata")]),
      identity: owner)
    let remote = GitOwnerFixture(
      identity: owner, file: "owner.txt", session: session, advertisesGit: ownerAdvertisesGit,
      previewText: ownerPreviewText, githubMethods: githubMethods)
    let local = GitOwnerFixture(identity: viewer, file: viewerFile)
    let client = ServerServiceClient(transport: local)
    let database = try clientDatabase ?? StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: database, runtimeTraceRecorder: runtimeTrace,
      activityEventStore: InMemoryActivityEventSink(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: rows),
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
      clientDatabase: database, adapter: { _ in terminal })
    let fixture = LocalGitFixture(
      runtime: runtime, local: local, remote: remote, owner: owner, viewer: viewer, terminal: terminal)
    try fixture.applyListing()
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    assertSuccess(runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"), context: runtime.currentActionContextSnapshot()))
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitUntil { fixture.files.map(\.path) == [viewerFile] }
    try await local.waitForWatch()
    return fixture
  }

  func waitForPullRequestTarget(in graph: ForwardedWorkspaceGraph) async throws {
    try await waitUntil {
      let context = graph.actionContext()
      guard context.repo?.hasUnstagedChanges == true,
        let model = graph.git?.store.currentActionModel(context: context)
      else { return false }
      // No panel is on screen here to ask for the list.
      let panel = GitPanelPullRequestModel(
        projection: nativeGitHubPullRequestsProjection(model), isAttached: true)
      if let look = panel.loadOnOpenRequest { _ = try? await graph.dispatchAsync(look) }
      guard let id = panel.rows.first?.targetID else { return false }
      let open = ActionRequest(id: "github.open_pull_request", payload: ["target_id": .string(id)])
      return ActionDispatcher(registry: graph.actionRegistry).availability(open, context: context) == .available
    }
  }

  func waitUntil(_ predicate: () async -> Bool) async throws {
    for _ in 0..<200 {
      if await predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ServerServiceError.timeout
  }

  /// Wakes the viewer's Git watch and returns once the refresh it triggers has reached the fixture,
  /// so a test can prove its assertion holds while background refreshes are in flight.
  func forceBackgroundRefresh(on fixture: GitOwnerFixture) async throws {
    let before = await fixture.gitRequests
    await fixture.changeFile(to: "background-refresh.txt")
    try await waitUntil { await fixture.gitRequests > before }
  }

  func assertSuccess(_ result: ActionDispatchResult) {
    guard case .succeeded = result else { return XCTFail("Action failed: \(result)") }
  }
}
