import AppKit
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

/// The Files panel's search box searches the SSH folder its tree shows, on the owner and on a
/// viewer, through the folder's one index.
extension ForwardedFilesOwnershipTests {
  private func panel(_ runtime: IbudoRuntime) -> FileTreePanelModel {
    FileTreePanelModel(presentation: runtime.fileTreePanelPresentation())
  }

  private func rows(_ text: String, in runtime: IbudoRuntime) -> [String] {
    panel(runtime).visibleSearchRows(for: .init(searchQuery: text)).map(\.absolutePath)
  }

  private func searchStatus(_ text: String, in runtime: IbudoRuntime) -> String? {
    panel(runtime).searchStatusLabel(for: .init(searchQuery: text))
  }

  /// Types into the search box as the view does, with the identity it renders.
  private func type(_ text: String, in runtime: IbudoRuntime) throws {
    let model = panel(runtime)
    XCTAssertTrue(model.showsSearchField)
    runtime.updateFileTreePanelSearchQuery(
      FileTreePanelViewState(searchQuery: text).searchQueryRequest(model: model),
      expectedIdentity: try XCTUnwrap(model.searchSnapshot?.identity))
  }

  private func search(
    _ text: String, in runtime: IbudoRuntime, finds paths: [String],
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try type(text, in: runtime)
    try await waitForFiles(file: file, line: line) { self.rows(text, in: runtime) == paths }
  }

  private func waitForSSHRoot(_ root: String, in runtime: IbudoRuntime) async throws {
    try await waitForFiles {
      let model = self.panel(runtime)
      return model.state.rootContext?.isRemote == true && model.state.rootContext?.rootPath == root
        && !model.visibleRows.isEmpty
    }
  }

  private func showFiles(
    _ viewer: IbudoRuntime, _ graph: ForwardedWorkspaceGraph
  ) async throws {
    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")))
    try await waitForSSHRoot("/repo", in: viewer)
  }

  private func showFiles(_ runtime: IbudoRuntime) async throws {
    assertSSHDiffAction(
      runtime.actionDispatcher.dispatch(
        .init(id: "workspace_tab.toggle_files_sidebar"),
        context: runtime.currentActionContextSnapshot()))
    await runtime.reconcileFileTreeRuntimes()
    try await waitForSSHRoot("/repo", in: runtime)
  }

  private func waitForHeldIndex(_ ssh: OwnerPaneService) async throws {
    for _ in 0..<400 {
      if await ssh.isFileSearchPaused { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("The index open never reached the helper")
  }

  private func waitForPoll(_ ssh: OwnerPaneService) async throws {
    for _ in 0..<400 {
      if await ssh.indexRequests.contains("changes:/repo") { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("The index was never followed")
  }

  private func openFirstResult(
    _ query: String, in viewer: IbudoRuntime, _ graph: ForwardedWorkspaceGraph
  ) throws {
    let model = panel(viewer)
    let row = try XCTUnwrap(model.visibleSearchRows(for: .init(searchQuery: query)).first)
    assertSSHDiffAction(graph.dispatch(model.openPreviewRequest(for: row)))
  }

  func testViewerPanelSearchReadsTheSSHFolderThroughTheOwnerAndTypesWarm() async throws {
    let local = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (owner, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(viewerService: local)
    try await showFiles(viewer, graph)

    try await search("notes", in: viewer, finds: ["/repo/notes.txt"])
    let warm = await ssh.indexRequests
    XCTAssertEqual(warm, ["open:/repo", "page:/repo"])
    for query in ["n", "no", "other"] {
      try await search(
        query, in: viewer, finds: query == "other" ? ["/repo/other.txt"] : ["/repo/notes.txt"])
    }

    let typed = await ssh.indexRequests
    XCTAssertEqual(typed, warm)
    let ownerRequests = await owner.fileRequests
    XCTAssertFalse(
      ownerRequests.contains("files.index.open"), "a remote folder must not search the owner's disk"
    )
    let localRequests = await local.fileRequests
    XCTAssertEqual(localRequests, [], "nor the viewer's")
  }

  func testViewerPanelHasNoSearchBoxWhenTheOwnerCannotSearchSSHFolders() async throws {
    let (_, _, viewer, graph) = try await viewerWithFocusedSSHDiff(
      omitting: ForwardedFilesRuntime.sshSearchMethods)
    try await showFiles(viewer, graph)

    XCTAssertFalse(panel(viewer).showsSearchField)
  }

  func testViewerPanelOpensAHitAndKeepsFollowingWithThePreviewFocused() async throws {
    SSHFileSearchIndexHost.feedRetryDelayForTesting = .milliseconds(5)
    defer { SSHFileSearchIndexHost.feedRetryDelayForTesting = nil }
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    await ssh.setIndexedFiles(["sub/deep.txt"])
    await ssh.setIndexWatching(true)
    try await showFiles(viewer, graph)
    try await search("deep", in: viewer, finds: ["/repo/sub/deep.txt"])

    try openFirstResult("deep", in: viewer, graph)
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    XCTAssertEqual(preview.filePreviewContext?.location.remote?.path, "/repo/sub/deep.txt")
    try await waitForFiles { graph.actionContext().selectedPane?.id == preview.id }
    XCTAssertEqual(rows("deep", in: viewer), ["/repo/sub/deep.txt"])
    await ssh.publishIndexChange(adding: ["sub/deeper.txt"])

    try await waitForFiles {
      self.rows("deep", in: viewer).sorted() == ["/repo/sub/deep.txt", "/repo/sub/deeper.txt"]
    }
    let opens = await indexOpens(ssh)
    XCTAssertEqual(opens, ["open:/repo"])
  }

  func testViewerPanelWorksForAPreviewWhoseSourceIsInAnotherTab() async throws {
    let (owner, ssh) = try recoveredPreviewOwner()
    await ssh.allowCapturedFileReads(root: "/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.union(Self.fileMethods))
    try await waitForFiles {
      guard case .text = graph.files.previews.model(for: "ssh-preview")?.content else {
        return false
      }
      return true
    }
    try await showFiles(viewer, graph)
    try await search("other", in: viewer, finds: ["/repo/other.txt"])

    try openFirstResult("other", in: viewer, graph)

    try await waitForPreview(of: "/repo/other.txt", in: graph)
  }

  func testViewerPanelPreviewsTheTargetOfASymlinkHit() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    await ssh.setIndexedFiles(["sub/link.txt"], kinds: ["sub/link.txt": "symlink"])
    await ssh.setLink("/repo/sub/link.txt", to: "/repo/sub/target.txt")
    try await showFiles(viewer, graph)
    try await search("link", in: viewer, finds: ["/repo/sub/link.txt"])

    try openFirstResult("link", in: viewer, graph)

    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    XCTAssertEqual(preview.filePreviewContext?.location.remote?.path, "/repo/sub/target.txt")
  }

  func testOwnerPanelSharesThePaletteIndexAndActsOnAHitInAnUnexpandedFolder() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    await ssh.setIndexedFiles(["notes.txt", "sub/deep.txt"])
    try await showFiles(runtime)
    let palette = runtime.commandPaletteController
    await searchFiles("notes", in: palette, context: runtime.currentActionContextSnapshot())
    XCTAssertEqual(palette.flatRows.map(\.subtitle), ["/repo/notes.txt"])
    palette.close()

    try await search("deep", in: runtime, finds: ["/repo/sub/deep.txt"])
    let opens = await indexOpens(ssh)
    XCTAssertEqual(opens, ["open:/repo"])

    let model = panel(runtime)
    let row = try XCTUnwrap(model.visibleSearchRows(for: .init(searchQuery: "deep")).first)
    assertSSHDiffAction(
      runtime.actionDispatcher.dispatch(
        model.copyPathRequest(for: row), context: runtime.currentActionContextSnapshot()))
    XCTAssertEqual(pasteboard.string(forType: .string), "/repo/sub/deep.txt")
    assertSSHDiffAction(
      runtime.actionDispatcher.dispatch(
        model.openPreviewRequest(for: row), context: runtime.currentActionContextSnapshot()))
    let preview = try await openedPreview(in: runtime.workspaceTabStore)
    XCTAssertEqual(preview.filePreviewContext?.location.remote?.path, "/repo/sub/deep.txt")
  }

  func testOwnerPanelSearchesAnSSHTerminalsOwnFolder() async throws {
    let (ssh, runtime) = try await ownerWithFocusedSSHDiff()
    try await showFiles(runtime)
    assertSSHDiffAction(
      runtime.actionDispatcher.dispatch(
        .init(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
            "pane_id": .string("nested-pane"),
          ]), context: runtime.currentActionContextSnapshot()))
    await runtime.reconcileFileTreeRuntimes()
    try await waitForSSHRoot("/srv/next", in: runtime)

    try await search("notes", in: runtime, finds: ["/srv/next/notes.txt"])

    let opens = await indexOpens(ssh)
    XCTAssertEqual(opens, ["open:/srv/next"])
  }

  func testNoiseNameChangeShowsTheOldResultsAsIndexingUntilTheNewScanLands() async throws {
    var files = IbudoConfig.Files(noise: ["before"])
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff(
      configurationProvider: { filesConfiguration(files) })
    try await showFiles(viewer, graph)
    try await search("notes", in: viewer, finds: ["/repo/notes.txt"])
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }

    files = IbudoConfig.Files(noise: ["after"])
    viewer.applyNoiseNames()
    try await waitForHeldIndex(ssh)
    XCTAssertEqual(
      panel(viewer).searchStatusLabel(for: .init(searchQuery: "notes")), "Indexing")
    XCTAssertEqual(rows("notes", in: viewer), ["/repo/notes.txt"])
    // The view sends the query again when the folder's identity changes.
    try type("notes", in: viewer)
    XCTAssertEqual(rows("notes", in: viewer), ["/repo/notes.txt"])

    await ssh.setIndexedFiles(["notes2.txt"])
    await ssh.resumeFileSearch()
    try await waitForFiles { self.rows("notes", in: viewer) == ["/repo/notes2.txt"] }
    XCTAssertEqual(panel(viewer).searchStatusLabel(for: .init(searchQuery: "notes")), nil)
  }

  func testViewerPanelRetriesAReadRefusedByAFocusMove() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    try await showFiles(viewer, graph)
    let diffID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    try type("notes", in: viewer)
    try await waitForHeldIndex(ssh)

    // The pane is clicked again while the helper reads.
    _ = graph.claimFocus(diffID, in: graph.workspaceStore.selectedTabStore.selectedTabID)
    await ssh.resumeFileSearch()

    try await waitForFiles { self.rows("notes", in: viewer) == ["/repo/notes.txt"] }
    let opens = await indexOpens(ssh)
    XCTAssertEqual(opens, ["open:/repo", "open:/repo"])
  }

  func testViewerPanelKeepsFollowingAfterItsOwnPaneIsClickedAgain() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    await ssh.setIndexWatching(true)
    try await showFiles(viewer, graph)
    try await search("notes", in: viewer, finds: ["/repo/notes.txt"])
    try await waitForPoll(ssh)

    // The folder is the same, but the poll the helper holds now is refused.
    let diffID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    _ = graph.claimFocus(diffID, in: graph.workspaceStore.selectedTabStore.selectedTabID)
    await ssh.publishIndexChange(adding: ["notes2.txt"])

    try await waitForFiles {
      self.rows("notes", in: viewer).sorted() == ["/repo/notes.txt", "/repo/notes2.txt"]
    }
  }

  func testHiddenViewerPanelStopsFollowingAndCatchesUpWhenShown() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    await ssh.setIndexWatching(true)
    try await showFiles(viewer, graph)
    try await search("notes", in: viewer, finds: ["/repo/notes.txt"])
    try await waitForPoll(ssh)
    let search = graph.files.tree.store.sshSearch
    let identity = try XCTUnwrap(panel(viewer).searchSnapshot?.identity)

    assertSSHDiffAction(graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")))
    let diffID = try XCTUnwrap(graph.actionContext().selectedPane?.id)
    _ = graph.claimFocus(diffID, in: graph.workspaceStore.selectedTabStore.selectedTabID)
    // The poll in flight is refused, and nobody asks for the next one.
    try await Task.sleep(for: .milliseconds(80))
    let hidden = await ssh.indexRequests
    try await Task.sleep(for: .milliseconds(80))
    let later = await ssh.indexRequests
    XCTAssertEqual(later, hidden)

    await ssh.publishIndexChange(adding: ["notes2.txt"])
    try await showFiles(viewer, graph)
    try await waitForFiles { search.snapshot(for: identity).results.count == 2 }
  }

  func testViewerPanelSearchClearedOverALocalPaneStaysEnded() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, otherSplit: true)
    let (viewer, graph) = try await makeRuntime(
      viewer: FilesOwnerFixture(
        replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run")),
      owner: owner,
      methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.union(Self.fileMethods))
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    await ssh.setIndexWatching(true)
    await ssh.reportFileSearchCWD("/repo")
    _ = graph.claimFocus("nested-pane", in: tabID)
    try await showFiles(viewer, graph)
    try await search("notes", in: viewer, finds: ["/repo/notes.txt"])
    let identity = try XCTUnwrap(panel(viewer).searchSnapshot?.identity)

    _ = graph.claimFocus("other-terminal", in: tabID)
    try await waitForFiles {
      self.panel(viewer).state.rootContext.map { !$0.isRemote } == true
        && self.panel(viewer).searchSnapshot?.identity != nil
    }
    try type("", in: viewer)
    _ = graph.claimFocus("nested-pane", in: tabID)
    try await waitForSSHRoot("/repo", in: viewer)

    XCTAssertEqual(
      graph.files.tree.store.sshSearch.snapshot(for: identity).query.normalizedText, "")
  }

  func testViewerPanelKeepsResultsThroughAnSSHDropAndRefreshesThemOnReconnect() async throws {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.union(Self.fileMethods))
    graph.standInSSHServer(ssh)
    try await showFiles(viewer, graph)
    try await search("notes", in: viewer, finds: ["/repo/notes.txt"])
    let registry = graph.terminalRuntimeRegistry
    let generation = registry.managedSSHResource(for: "nested-pane")?.generation

    await ssh.simulateClosedConnection()
    try await waitForFiles { self.searchStatus("notes", in: viewer) == "Stale" }
    XCTAssertEqual(rows("notes", in: viewer), ["/repo/notes.txt"])
    // The view sends the query again when the folder's identity changes.
    try type("notes", in: viewer)
    XCTAssertEqual(rows("notes", in: viewer), ["/repo/notes.txt"])
    let model = panel(viewer)
    let row = try XCTUnwrap(model.visibleSearchRows(for: .init(searchQuery: "notes")).first)
    if case .succeeded = graph.dispatch(model.openPreviewRequest(for: row)) {
      XCTFail("A kept result opened without a connection")
    }

    await ssh.setIndexedFiles(["notes2.txt"])
    _ = try await ssh.reconnectFromServer(paneID: "nested-pane", expectedGeneration: generation)
    var shown: Set<[String]> = []
    try await waitForFiles {
      let found = self.rows("notes", in: viewer)
      shown.insert(found)
      return found == ["/repo/notes2.txt"]
    }
    XCTAssertEqual(shown.subtracting([["/repo/notes.txt"], ["/repo/notes2.txt"]]), [])
    XCTAssertNil(searchStatus("notes", in: viewer))
  }

  func testViewerPanelDropsAnAnswerThatLandsAfterAnSSHDisconnect() async throws {
    let (_, ssh, viewer, graph) = try await viewerWithFocusedSSHDiff()
    try await showFiles(viewer, graph)
    await ssh.holdFileSearch(root: "/repo")
    addTeardownBlock { await ssh.resumeFileSearch() }
    try type("notes", in: viewer)
    let identity = try XCTUnwrap(panel(viewer).searchSnapshot?.identity)
    try await waitForHeldIndex(ssh)

    await ssh.simulateClosedConnection()
    try await waitForFiles { self.searchStatus("notes", in: viewer) == "Unavailable" }
    await ssh.resumeFileSearch()
    for _ in 0..<20 { try await Task.sleep(for: .milliseconds(2)) }

    let dropped = graph.files.tree.store.sshSearch.snapshot(for: identity)
    XCTAssertEqual(dropped.results, [])
    XCTAssertEqual(dropped.status, .unavailable(.remoteUnavailable))
  }
}
