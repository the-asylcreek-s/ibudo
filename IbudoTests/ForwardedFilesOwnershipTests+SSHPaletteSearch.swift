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

  /// The helper index opens one search folder once; a later palette session refreshes it, and typing
  /// sends nothing. These are the opens of the folder, in order.
  func indexOpens(_ ssh: OwnerPaneService) async -> [String] {
    await ssh.indexRequests.filter { $0.hasPrefix("open:") }
  }

  func indexRefreshes(_ ssh: OwnerPaneService) async -> [String] {
    await ssh.indexRequests.filter { $0.hasPrefix("refresh:") }
  }

  func sshGitOwner() throws -> (FilesOwnerFixture, OwnerPaneService) {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let connection = ServerSSHGitConnection(
      resource: OwnerPaneService.persistedResource(owner: identity), sessionID: OwnerPaneService.helperID)
    let sshGit = GitOwnerFixture(identity: identity, file: "a.txt", ssh: connection)
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: sshGit)
    return (owner, ssh)
  }

  /// A viewer showing the owner's SSH workspace with the SSH diff pane focused. The terminal
  /// has moved to `/srv/next`, so only the diff pane names `/repo`.
  func viewerWithFocusedSSHDiff(
    localControlEndpointFactory: LocalControlEndpointFactory? = nil,
    sshProfiles: SSHProfileRuntimeStore = SSHProfileRuntimeStore(loadProfiles: { [] }),
    viewerService: FilesOwnerFixture = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run")),
    omitting: Set<String> = [],
    configurationProvider: (() -> ConfigurationBootstrapResult?)? = nil
  ) async throws -> (
    FilesOwnerFixture, OwnerPaneService, IbudoRuntime, ForwardedWorkspaceGraph
  ) {
    let (owner, ssh) = try sshGitOwner()
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      viewer: viewerService, owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods)
        .subtracting(omitting),
      localControlEndpointFactory: localControlEndpointFactory,
      sshProfiles: sshProfiles, configurationProvider: configurationProvider)
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let git = try XCTUnwrap(graph.git)
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    try await waitForFiles {
      git.store.model(for: tabID)?.state.resolvedContext?.snapshot?.workingTree.changedFiles.first?.path == "a.txt"
    }
    assertSSHDiffAction(viewer.actionDispatcher.dispatch(
      .init(id: "git.open_diff_pane", payload: ["path": .string("a.txt")]),
      context: graph.actionContext()))
    let diff = try await awaitDiffPane(in: graph.workspaceStore.selectedTabStore)
    await ssh.allowCapturedFileReads(root: "/repo")
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      graph.liveSSHContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD?.path == "/srv/next"
    }
    _ = graph.claimFocus(diff.id, in: tabID)
    XCTAssertEqual(graph.actionContext().selectedPane?.id, diff.id)
    return (owner, ssh, viewer, graph)
  }

  /// The owner Mac's own runtime over the fixture's session.
  func ownerRuntime(_ owner: FilesOwnerFixture) async throws -> IbudoRuntime {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let client = ServerServiceClient(transport: owner)
    let snapshot = try await ServerSessionService(client: client, identity: identity).read().value
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(), pasteboard: pasteboard,
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: snapshot.snapshot.storageRows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    addTeardownBlock { @MainActor in
      runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    return runtime
  }

  /// The owner's own runtime with the SSH diff pane focused, like the viewer fixture above.
  func ownerWithFocusedSSHDiff() async throws -> (OwnerPaneService, IbudoRuntime) {
    let (owner, ssh) = try sshGitOwner()
    await ssh.reportFileSearchCWD("/repo")
    let runtime = try await ownerRuntime(owner)
    // A late usage-score load legitimately refreshes and re-ranks Files, so settle it before counting searches.
    await runtime.waitForPendingCommandUsageLoad()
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
    runtime.serveDiffOpens()
    dispatch("git.open_diff_pane", ["path": .string("a.txt")])
    let diff = try await awaitDiffPane(in: runtime)
    await ssh.allowCapturedFileReads(root: "/repo")
    await ssh.reportFileSearchCWD("/srv/next")
    try await waitForFiles {
      runtime.refreshedTerminalLikeContext(paneID: "nested-pane", tabID: tabID)?.remoteCWD == "/srv/next"
    }
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, diff.id)
    _ = runtime.paneCreateServer
    return (ssh, runtime)
  }

  func searchFiles(_ query: String, in palette: CommandPaletteController, context: ActionContextSnapshot)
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
    let searches = await indexOpens(ssh)
    XCTAssertEqual(searches, ["open:/repo"])

    // Open Preview from the diff's row; the preview pane is then the focused remote folder.
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let preview = try await openedPreview(in: runtime.workspaceTabStore)
    XCTAssertEqual(preview.filePreviewContext?.location.remote?.rootPath, "/repo")
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, preview.id)

    await searchFiles("other", in: palette, context: runtime.currentActionContextSnapshot())
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/other.txt"])
  }

  /// The palette opens the index once, then ranks every keystroke from the mirror: nothing more goes
  /// to the remote host while the user types.
  func testOwnerPaletteWarmTypingSendsNoRemoteRequest() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController
    palette.open(context: runtime.currentActionContextSnapshot(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("n")
    await palette.waitForPendingSearchForTesting()
    let warm = await ssh.indexRequests
    XCTAssertEqual(warm, ["open:/repo", "page:/repo"])

    for query in ["no", "not", "notes", "notes.t", "other"] {
      palette.updateQuery(query)
      await palette.waitForPendingSearchForTesting()
    }

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/other.txt"])
    let typed = await ssh.indexRequests
    XCTAssertEqual(typed, warm)
  }

  /// A folder the helper watches is followed through the owner while the palette is open: a file
  /// created or removed there shows in results without reopening the palette or typing.
  func testViewerPaletteFollowsAWatchedSSHFolder() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    await ssh.setIndexWatching(true)
    let palette = viewer.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("created")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.subtitle), [])

    await ssh.publishIndexChange(adding: ["created.txt"], removing: ["notes.txt"])
    // No keystroke: the followed delta alone makes the open palette rank again.
    var created: [String?] = []
    for _ in 0..<300 where created.isEmpty {
      await palette.waitForPendingSearchForTesting()
      created = palette.flatRows.map(\.subtitle)
      if created.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    }
    XCTAssertEqual(created, ["/repo/created.txt"])
    palette.updateQuery("notes")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.subtitle), [])
    let requests = await ssh.indexRequests
    XCTAssertEqual(requests.filter { $0.hasPrefix("open:") }, ["open:/repo"])
    XCTAssertTrue(requests.contains("changes:/repo"))
    XCTAssertFalse(requests.contains { $0.hasPrefix("refresh:") })
  }

  func testViewerPaletteWarmTypingSendsNoRemoteRequest() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("n")
    await palette.waitForPendingSearchForTesting()
    let warm = await ssh.indexRequests
    XCTAssertEqual(warm, ["open:/repo", "page:/repo"])

    for query in ["no", "not", "notes", "notes.t", "other"] {
      palette.updateQuery(query)
      await palette.waitForPendingSearchForTesting()
    }

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/other.txt"])
    let typed = await ssh.indexRequests
    XCTAssertEqual(typed, warm)
  }

  func testOwnerFilesScopeKeepsItsSSHSearchWhenTheRepoGitDataChanges() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController
    let model = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.currentActionModel(
        context: runtime.currentActionContextSnapshot()))
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    palette.open(context: runtime.currentActionContextSnapshot(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("notes")
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let paused = await ssh.isFileSearchPaused
    XCTAssertTrue(paused)

    // Opening the palette refreshes Git; its data can land while the remote search runs.
    model.scopeData.revision += 1
    for _ in 0..<20 { await Task.yield() }
    await ssh.resumeFileSearch()
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    let searches = await indexOpens(ssh)
    XCTAssertEqual(searches, ["open:/repo"])
  }

  /// Snippets, SSH profiles and GitHub data load in the background and can land while the palette
  /// is open; none of them feeds a Files row, so none may repeat the remote search.
  func testFilesScopeKeepsItsSSHSearchWhenUnrelatedSourcesRefresh() async throws {
    let profiles = SSHProfileRuntimeStore(loadProfiles: { [] })
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(sshProfiles: profiles)
    let palette = viewer.commandPaletteController
    await searchFiles("notes", in: palette, context: graph.actionContext())
    let before = await indexOpens(ssh)
    XCTAssertEqual(before, ["open:/repo"])

    viewer.refreshSnippets()
    graph.githubDidChange()
    profiles.refresh()
    await profiles.waitForPendingLoadForTesting()
    await palette.waitForPendingSearchForTesting()

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    let after = await indexOpens(ssh)
    XCTAssertEqual(after, before)
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"))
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

    // The owner palette keeps no result of the dropped diff root.
    XCTAssertEqual(palette.flatRows.map(\.subtitle), [])
  }

  func testViewerPaletteSearchesTheFocusedSSHDiffRootThroughTheOwner() async throws {
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController

    await searchFiles("notes", in: palette, context: graph.actionContext())

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, SSHPaletteFileSource.previewAction)
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, ["open:/repo"])
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"), "a remote folder must not search the owner's disk")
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
    let helperSearches = await indexOpens(ssh)
    XCTAssertEqual(helperSearches, ["open:/repo"], "the preview reads the same folder through the same session")
    let refreshes = await indexRefreshes(ssh)
    XCTAssertEqual(refreshes, ["refresh:/repo"], "a second palette session refreshes it once")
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

    // The palette retargets to the terminal's own folder; nothing of the diff root survives.
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/srv/next/notes.txt"])
  }

  /// The registry refuses a diff root read the moment its pane stops being selected, even after
  /// the helper has answered.
  func testViewerRegistryRefusesTheSSHDiffRootReadOnceAnotherPaneIsFocused() async throws {
    let (_, ssh, _, graph) = try await viewerWithFocusedSSHDiff()
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let diffID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    let folder = try XCTUnwrap(graph.files.sshPaletteFolder(in: graph.actionContext()))
    XCTAssertEqual(folder.root, "/repo")
    XCTAssertEqual(folder.origin?.paneID, diffID)
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    let read = Task { @MainActor in
      try await SSHPaletteFileSource.readIndex(
        folder, .open(root: "/repo", noise: []), registry: graph.terminalRuntimeRegistry
      ) { graph.actionContext().selectedPane?.id == diffID ? graph.focusRevision : nil }
    }
    for _ in 0..<200 {
      if await ssh.isFileSearchPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let reachedHelper = await ssh.isFileSearchPaused
    XCTAssertTrue(reachedHelper)

    _ = graph.claimFocus("nested-pane", in: tabID)
    await ssh.resumeFileSearch()
    do {
      _ = try await read.value
      XCTFail("A diff root read must not outlive the diff's selection")
    } catch {
      XCTAssertEqual(error as? SSHRemoteFilesError, .staleContext)
    }
  }

  func testOwnerPaletteRefusesAFocusedSSHDiffAndPreviewOnceTheirSessionEnded() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController
    let tabID = runtime.workspaceTabStore.selectedTabID
    let diffID = try XCTUnwrap(runtime.currentActionContextSnapshot().selectedPane?.id)
    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    let previewID = try await openedPreview(in: runtime.workspaceTabStore).id
    let searchesBefore = await indexOpens(ssh).count

    await ssh.simulateClosedConnection()
    try await waitForFiles {
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state != .ready
    }
    for pane in [previewID, diffID] {
      assertSSHDiffAction(runtime.actionDispatcher.dispatch(
        .init(id: "pane.focus", payload: [
          "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string(pane.rawValue),
        ]), context: runtime.currentActionContextSnapshot()))
      XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, pane)
      await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())
      XCTAssertEqual(palette.flatRows.map(\.subtitle), [], "\(pane)")
      XCTAssertEqual(palette.renderModel.feedback, Self.unavailableNote, "\(pane)")
    }
    let searchesAfter = await indexOpens(ssh).count
    XCTAssertEqual(searchesAfter, searchesBefore, "an ended session must not be searched")
  }

  func testViewerPaletteRefusesAFocusedSSHDiffAndPreviewOnceTheirSessionEnded() async throws {
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let diffID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    await searchFiles("notes", in: palette, context: graph.actionContext())
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    try await waitForFiles {
      graph.actionContext().selectedPane.map { pane in
        graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
          .first { $0.id == pane.id }?.filePreviewContext?.location.remote?.rootPath == "/repo"
      } == true
    }
    let previewID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    let searchesBefore = await indexOpens(ssh).count

    await ssh.simulateClosedConnection()
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state != .ready
    }
    for pane in [previewID, diffID] {
      _ = graph.claimFocus(pane, in: tabID)
      XCTAssertEqual(graph.actionContext().selectedPane?.id, pane)
      await searchFiles("notes", in: palette, context: graph.actionContext())
      XCTAssertEqual(palette.flatRows.map(\.subtitle), [], "\(pane)")
      XCTAssertEqual(palette.renderModel.feedback, Self.unavailableNote, "\(pane)")
    }
    let searchesAfter = await indexOpens(ssh).count
    XCTAssertEqual(searchesAfter, searchesBefore, "an ended session must not be searched")
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"), "never the owner's disk")
  }

  /// The state after `file_preview.refresh` recovered a preview to another SSH pane: the preview
  /// sits in the selected tab, and its source is the SSH pane in another tab.
  func recoveredPreviewOwner() throws -> (FilesOwnerFixture, OwnerPaneService) {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let resource = OwnerPaneService.persistedResource(owner: identity)
    let profile = try SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture owner",
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date())
    let context = SSHTerminalPaneContext(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), serverResource: resource)
    let location = try RemoteFileLocation(
      sourcePaneContentID: "nested-pane", launchIdentity: context.launchIdentity,
      rootPath: "/repo", path: "/repo/notes.txt")
    let sshTab: WorkspaceTabID = "files-tab"
    let previewTab: WorkspaceTabID = "preview-tab"
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: previewTab,
      tabs: [
        SessionRestoreFixture.tabPayload(id: sshTab, focusedPaneID: "nested-pane"),
        SessionRestoreFixture.tabPayload(id: previewTab, focusedPaneID: "ssh-preview"),
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "nested-pane", tabID: sshTab, kind: .sshTerminal, terminalContext: nil,
          sshTerminalContext: context),
        SessionRestoreFixture.panePayload(
          id: "ssh-preview", tabID: previewTab, kind: .filePreview, terminalContext: nil,
          filePreviewContext: .init(location: .remote(location))),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: sshTab, paneIDs: ["nested-pane"], slotIDs: ["nested-slot"]),
        SessionRestoreFixture.layoutPayload(
          tabID: previewTab, paneIDs: ["ssh-preview"], slotIDs: ["preview-slot"]),
      ])
    let ssh = OwnerPaneService(rows: rows, readyHelper: true, reportsCWD: true)
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows))],
      identity: identity, files: ["/repo/other.txt": "owner"], sshOwner: ssh)
    return (owner, ssh)
  }

  func testOwnerPaletteSearchesAPreviewWhoseSourceIsInAnotherTab() async throws {
    let (owner, ssh) = try recoveredPreviewOwner()
    await ssh.allowCapturedFileReads(root: "/repo")
    let client = ServerServiceClient(transport: owner)
    let snapshot = try await ServerSessionService(
      client: client, identity: ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    ).read().value
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: snapshot.snapshot.storageRows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    addTeardownBlock { @MainActor in
      runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations()
      await runtime.gitRuntimeCoordinator.stopRefreshRuntime()
    }
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: runtime.workspaceTabStore)
    try await waitForFiles {
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state == .ready
    }
    let context = runtime.currentActionContextSnapshot()
    XCTAssertEqual(context.selectedPane?.id, "ssh-preview")
    XCTAssertNotEqual(context.workspaceTab?.id, "files-tab")

    await searchFiles("notes", in: runtime.commandPaletteController, context: context)

    XCTAssertEqual(runtime.commandPaletteController.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    let searches = await indexOpens(ssh)
    XCTAssertEqual(searches, ["open:/repo"])
  }

  func testViewerPaletteAndPreviewReadThroughASourceInAnotherTab() async throws {
    let (owner, ssh) = try recoveredPreviewOwner()
    await ssh.allowCapturedFileReads(root: "/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.union(Self.fileMethods))
    XCTAssertEqual(graph.actionContext().selectedPane?.id, "ssh-preview")
    XCTAssertNotEqual(graph.actionContext().workspaceTab?.id, "files-tab")
    let palette = viewer.commandPaletteController
    try await waitForFiles {
      graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state == .ready
    }

    await searchFiles("notes", in: palette, context: graph.actionContext())
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: "ssh-preview")?.content else {
        return false
      }
      return content.text == "owner preview"
    }

    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    let helperRequests = await ssh.fileRequests
    let opens = await indexOpens(ssh)
    XCTAssertEqual(opens, ["open:/repo"])
    XCTAssertTrue(helperRequests.contains("fs.read:/repo/notes.txt"))
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(ownerRequests.contains("files.index.open"), "never the owner's disk")

    await searchFiles("other", in: palette, context: graph.actionContext())
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    try await waitForPreview(of: "/repo/other.txt", in: graph)
  }

  func waitForPreview(
    of path: String, in graph: ForwardedWorkspaceGraph, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    try await waitForFiles(file: file, line: line) {
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.contains {
        $0.filePreviewContext?.location.remote?.path == path
      } == true
    }
  }

  // MARK: The preview of a picked result holds the keyboard on the Mac that picked it

  /// Settles after the pane arrived: the palette's own focus restore and the opener's focus both
  /// run on the main actor right after it.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(250)) }

  /// The palette restores the focus it captured when its dispatch ends. The preview must hold the
  /// keyboard by then, so the restore is superseded: the dispatch has to wait for the open.
  func testOwnerPaletteSSHResultPreviewHoldsTheKeyboardWhenThePaletteFinishes() async throws {
    let (_, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController
    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())

    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()

    let preview = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(runtime.currentActionContextSnapshot().selectedPane?.id, preview.id)
  }

  func testViewerPaletteSSHResultPreviewHoldsTheKeyboardWhenThePaletteFinishes() async throws {
    let (_, _, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController
    await searchFiles("notes", in: palette, context: graph.actionContext())

    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()

    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first {
        $0.kind == .filePreview
      })
    XCTAssertEqual(graph.actionContext().selectedPane?.id, preview.id)
  }

  func testOwnerPaletteSSHResultPreviewDoesNotStealAKeyboardMovedDuringTheWait() async throws {
    let (_, runtime) = try await ownerWithFocusedSSHDiff()
    let palette = runtime.commandPaletteController
    let tabID = runtime.workspaceTabStore.selectedTabID
    let server = runtime.paneCreateServer
    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())
    server.holdsReplies = true
    palette.runSelected()
    try await waitForPaneArrival { server.received.count == 1 }

    assertSSHDiffAction(runtime.actionDispatcher.dispatch(
      .init(id: "pane.focus", payload: [
        "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string("nested-pane"),
      ]), context: runtime.currentActionContextSnapshot()))
    server.releaseReplies()
    await palette.waitForPendingDispatchForTesting()
    _ = try await openedPreview(in: runtime.workspaceTabStore)
    try await settle()

    XCTAssertEqual(runtime.paneKeyboardOwner(in: tabID), "nested-pane")
  }

  func testViewerPaletteSSHResultPreviewDoesNotStealAKeyboardMovedDuringTheWait() async throws {
    let (_, _, viewer, graph) = try await viewerWithFocusedSSHDiff()
    let palette = viewer.commandPaletteController
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let server = try XCTUnwrap(paneServer)
    await searchFiles("notes", in: palette, context: graph.actionContext())
    server.holdsReplies = true
    palette.runSelected()
    try await waitForPaneArrival { server.received.count == 1 }

    _ = graph.claimFocus("nested-pane", in: tabID)
    server.releaseReplies()
    await palette.waitForPendingDispatchForTesting()
    _ = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    try await settle()

    XCTAssertEqual(graph.actionContext().selectedPane?.id, "nested-pane")
  }
}
