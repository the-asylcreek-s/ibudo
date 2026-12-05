import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

/// ⌘P Files search follows the focused pane: a focused SSH diff or preview searches its remote
/// root through the source pane's managed session, on the owner and on a viewer, and never
/// falls back to local files.
extension ForwardedFilesOwnershipTests {
  private static let unavailableNote = "File search is unavailable for this remote folder."

  private func sshGitOwner() throws -> (FilesOwnerFixture, OwnerPaneService) {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    return (owner, ssh)
  }

  /// A viewer showing the owner's SSH workspace with the SSH diff pane focused. The terminal
  /// has moved to `/srv/next`, so only the diff pane names `/repo`.
  private func viewerWithFocusedSSHDiff() async throws -> (
    FilesOwnerFixture, OwnerPaneService, IbudoRuntime, ForwardedWorkspaceGraph
  ) {
    let (owner, ssh) = try sshGitOwner()
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let git = try XCTUnwrap(graph.git)
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForFiles {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles.first?.path == "a.txt"
    }
    assertSSHDiffAction(viewer.actionDispatcher.dispatch(
      .init(id: "git.open_diff_pane", payload: ["path": .string("a.txt")]),
      context: graph.actionContext()))
    let diff = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .diff })
    await ssh.allowCapturedFileReads(root: "/repo")
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/srv/next"
    }
    _ = graph.claimFocus(diff.id, in: tabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.id, diff.id)
    return (owner, ssh, viewer, graph)
  }

  /// The owner's own runtime with the SSH diff pane focused, like the viewer fixture above.
  private func ownerWithFocusedSSHDiff() async throws -> (OwnerPaneService, IbudoRuntime) {
    let (owner, ssh) = try sshGitOwner()
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    await ssh.reportFileSearchCWD("/repo")
    let client = ServerServiceClient(transport: owner)
    let snapshot = try await ServerSessionService(client: client, identity: identity).read().value
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: snapshot.snapshot.storageRows, restoreOnStartup: .lastSession),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    addTeardownBlock { @MainActor in
      runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    let tabID = runtime.workspaceTabStore.selectedTabID
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: runtime.workspaceTabStore)
    try await waitForFiles {
      runtime.currentActionContextSnapshot().lastTerminalLikePane?.remoteCWD == "/repo"
    }
    func dispatch(_ id: ActionID, _ payload: [String: ActionPayload] = [:]) {
      assertSSHDiffAction(runtime.actionDispatcher.dispatch(
        .init(id: id, payload: payload), context: runtime.currentActionContextSnapshot()))
    }
    dispatch("workspace_tab.toggle_git_sidebar")
    await runtime.reconcileGitFocusedRepoRuntime()
    try await waitForFiles {
      runtime.workspaceGitStore?.model(for: tabID)?.state.resolvedContext?.snapshot?
        .workingTree.changedFiles.map(\.path) == ["a.txt"]
    }
    dispatch("git.open_diff_pane", ["path": .string("a.txt")])
    let diff = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff })
    await ssh.allowCapturedFileReads(root: "/repo")
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      runtime.refreshedTerminalLikeContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD == "/srv/next"
    }
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, diff.id)
    return (ssh, runtime)
  }

  private func searchFiles(_ query: String, in palette: CommandPaletteController, context: ActionContextSnapshot)
    async
  {
    palette.close()
    palette.open(context: context, scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
  }

  func testOwnerPaletteSearchesTheFocusedSSHDiffRootThenItsPreviewAndNeverLocalFiles() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController

    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, SSHPaletteFileSource.previewAction)
    XCTAssertNotEqual(palette.renderModel.feedback, Self.unavailableNote)
    let searches = await ssh.fileRequests.filter { $0.hasPrefix("fs.search:") }
    XCTAssertEqual(searches, ["fs.search:/repo"])

    // Open Preview from the diff's row; the preview pane is then the focused remote folder.
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let preview = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(preview.filePreviewContext?.location.remote?.rootPath, "/repo")
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, preview.id)

    await searchFiles("other", in: palette, context: runtime.currentActionContextSnapshot())
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/other.txt"])
  }

  func testOwnerPaletteDropsTheSSHDiffRootOnceAnotherPaneIsFocused() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController
    let tabID = runtime.workspaceTabStore.selectedTabID
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    palette.open(context: runtime.currentActionContextSnapshot(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("notes")
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let paused = await ssh.isFileSearchPaused
    XCTAssertTrue(paused)

    assertSSHDiffAction(runtime.actionDispatcher.dispatch(
      .init(id: "pane.focus", payload: [
        "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string("nested-pane"),
      ]), context: runtime.currentActionContextSnapshot()))
    await ssh.resumeFileSearch()
    await palette.waitForPendingSearchForTesting()

    XCTAssertFalse(palette.flatRows.contains { $0.subtitle == "/repo/notes.txt" })
  }

  func testViewerPaletteSearchesTheFocusedSSHDiffRootThroughTheOwner() async throws {
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController

    await searchFiles("notes", in: palette, context: graph.actionContext())

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, SSHPaletteFileSource.previewAction)
    let helperSearches = await ssh.fileRequests.filter { $0.hasPrefix("fs.search:") }
    XCTAssertEqual(helperSearches, ["fs.search:/repo"])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.search"), "a remote folder must not search the owner's disk")
  }

  func testViewerPaletteSearchesTheFocusedSSHPreviewRoot() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController
    await searchFiles("notes", in: palette, context: graph.actionContext())
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    try await waitForFiles {
      graph.actionContext().selectedPane.map { pane in
        graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
          .first { $0.id == pane.id }?.filePreviewContext?.location.remote?.rootPath == "/repo"
      } == true
    }

    await searchFiles("other", in: palette, context: graph.actionContext())

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/other.txt"])
    let helperSearches = await ssh.fileRequests.filter { $0.hasPrefix("fs.search:") }
    XCTAssertEqual(helperSearches, ["fs.search:/repo", "fs.search:/repo"])
  }

  func testViewerPaletteDropsTheSSHDiffRootOnceAnotherPaneIsFocused() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("notes")
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let paused = await ssh.isFileSearchPaused
    XCTAssertTrue(paused)

    _ = graph.claimFocus("nested-pane", in: tabID)
    await ssh.resumeFileSearch()
    await palette.waitForPendingSearchForTesting()

    XCTAssertFalse(palette.flatRows.contains { $0.subtitle == "/repo/notes.txt" })
  }
}
