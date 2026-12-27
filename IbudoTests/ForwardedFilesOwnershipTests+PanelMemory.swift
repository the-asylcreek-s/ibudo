import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

/// Another Mac's Files panel remembers each tab's selection, open folders and filters.
extension ForwardedFilesOwnershipTests {
  private static func twoFolderRows() throws -> ServerSessionSnapshot {
    let tabs: [(tab: WorkspaceTabID, pane: PaneContentID, cwd: String)] = [
      ("files-tab", "files-terminal", "/repo"), ("other-tab", "other-terminal", "/other"),
    ]
    return ServerSessionSnapshot(
      rows: try SessionRestoreFixture.rows(
        selectedTabID: "files-tab",
        tabs: tabs.map { SessionRestoreFixture.tabPayload(id: $0.tab, focusedPaneID: $0.pane) },
        panes: tabs.map {
          SessionRestoreFixture.panePayload(
            id: $0.pane, tabID: $0.tab,
            terminalContext: SessionRestoreFixture.terminalContext(
              requestedCWD: $0.cwd, reportedCWD: $0.cwd))
        },
        layouts: tabs.map {
          SessionRestoreFixture.layoutPayload(
            tabID: $0.tab, paneIDs: [$0.pane], slotIDs: ["\($0.tab.rawValue)-slot"])
        }))
  }

  private static let folderFiles = [
    "/repo/.hidden": "owner", "/repo/sub/inner.txt": "owner", "/other/b.txt": "owner",
  ]

  private func names(_ path: String, in graph: ForwardedWorkspaceGraph) -> [String] {
    guard
      case .loaded(let listing, _) = graph.files.tree.presentation().state.directoryStates[path]
    else { return [] }
    return listing.entries.map(\.name)
  }

  private func run(_ id: ActionID, tab: WorkspaceTabID? = nil, in graph: ForwardedWorkspaceGraph) {
    let payload: [String: ActionPayload] =
      tab.map { ["workspace_tab_id": .string($0.rawValue)] } ?? [:]
    guard case .succeeded = graph.dispatch(.init(id: id, payload: payload)) else {
      return XCTFail("\(id.rawValue) was refused")
    }
  }

  func testAnOfflineServersPanelSaysSoAndOffersNoSearch() {
    let model = FileTreePanelModel(presentation: ForwardedFilesRuntime.unavailablePresentation)
    XCTAssertEqual(model.state.directoryState, .unavailable(.serverOffline))
    XCTAssertFalse(model.showsSearchField)
  }

  func testAnOfflinePanelKeepsItsRowsAndFollowsTheSelectedTab() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", try Self.twoFolderRows())],
      files: ["/repo/a.txt": "owner", "/other/b.txt": "owner"])
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { !self.names("/repo", in: graph).isEmpty }
    run("workspace_tab.select", tab: "other-tab", in: graph)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { !self.names("/other", in: graph).isEmpty }
    run("workspace_tab.select", tab: "files-tab", in: graph)
    try await waitForFiles { self.root(in: graph) == "/repo" }
    let rows = names("/repo", in: graph)

    graph.suspend()

    let kept = viewer.fileTreePanelPresentation()
    XCTAssertEqual(kept.state.rootContext?.rootPath, "/repo")
    XCTAssertEqual(names("/repo", in: graph), rows)
    XCTAssertTrue(FileTreePanelModel(presentation: kept).showsSearchField)
    // Only the selected tab's tree is held, so another tab says offline, not the last tree.
    run("workspace_tab.select", tab: "other-tab", in: graph)
    XCTAssertEqual(
      viewer.fileTreePanelPresentation().state.directoryState, .unavailable(.serverOffline))
    run("workspace_tab.select", tab: "files-tab", in: graph)
    XCTAssertEqual(viewer.fileTreePanelPresentation().state.rootContext?.rootPath, "/repo")
  }

  func testASearchTypedOfflineIsAnsweredAfterTheReturn() async throws {
    let layout = SessionPersistenceTransport.Reply.layout(
      "remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
    let owner = FilesOwnerFixture(replies: [layout], files: ["/repo/typed-offline.txt": "owner"])
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { !self.names("/repo", in: graph).isEmpty }

    graph.suspend()
    let query = FileSearchQuery(rawText: "typed-offline")
    viewer.updateFileTreePanelSearchQuery(
      query,
      expectedIdentity: try XCTUnwrap(viewer.fileTreePanelPresentation().searchSnapshot?.identity))
    try graph.resume(JSONDecoder().decode(ServerSessionService.ReadResult.self, from: layout.encoded()))

    try await waitForFiles {
      let search = viewer.fileTreePanelPresentation().searchSnapshot
      return search?.query == query && search?.results.count == 1
    }
  }

  /// A preview drawn offline has comments off, and only this redraws it.
  func testWhatWasDrawnOfflineIsDrawnAgainOnTheReturn() async throws {
    let layout = SessionPersistenceTransport.Reply.layout(
      "remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
    let (_, graph) = try await makeRuntime(owner: FilesOwnerFixture(replies: [layout]))
    graph.suspend()
    var redrawn = false
    XCTAssertFalse(
      withObservationTracking {
        graph.servicesAvailable
      } onChange: {
        MainActor.assumeIsolated { redrawn = true }
      })

    try graph.resume(JSONDecoder().decode(ServerSessionService.ReadResult.self, from: layout.encoded()))

    XCTAssertTrue(redrawn)
  }

  private func root(in graph: ForwardedWorkspaceGraph) -> String? {
    graph.files.tree.presentation().state.rootContext?.rootPath
  }

  private func viewerOfAnSSHFolder(git: GitOwnerFixture? = nil, previewRoot: String? = nil)
    async throws -> (OwnerPaneService, IbudoRuntime, ForwardedWorkspaceGraph)
  {
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, git: git, previewRoot: previewRoot)
    await ssh.reportFileSearchCWD("/repo")
    let (viewer, graph) = try await makeRuntime(
      owner: owner,
      methods: ForwardedGitRuntime.requiredMethods.union(["ssh.git.capabilities"])
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods).union(Self.fileMethods))
    graph.standInSSHServer(ssh)
    await ssh.publishSSH(state: "connected", milestones: [])
    return (ssh, viewer, graph)
  }

  func testATreeKeptThroughADropGoesWhenItNoLongerBelongsToTheFocusedPane() async throws {
    for exitsCleanly in [false, true] {
      let (ssh, viewer, graph) = try await viewerOfAnSSHFolder(previewRoot: "/srv/other")
      await ssh.allowCapturedFileReads(root: "/srv/other")
      defer { withExtendedLifetime(viewer) {} }
      run("workspace_tab.toggle_files_sidebar", in: graph)
      try await waitForFiles { !self.names("/repo", in: graph).isEmpty }
      await ssh.simulateClosedConnection()
      try await waitForFiles {
        graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state
          != .ready
      }
      graph.files.reconcile()
      try await Task.sleep(for: .milliseconds(30))
      XCTAssertEqual(root(in: graph), "/repo", "The drop keeps the tree")

      if exitsCleanly {
        await ssh.publishSSH(state: "disconnected", milestones: [], exitCode: 0)
      } else {
        _ = graph.claimFocus("ssh-preview", in: "files-tab")
      }
      graph.files.reconcile()
      try await waitForFiles { self.root(in: graph) == nil }
    }
  }

  /// Hiding a Mac ends its SSH viewers, so on return its SSH folder cannot be read at first.
  func testAForwardedSSHFolderStaysThroughAWorkspaceSwitch() async throws {
    let identity = ServerIdentity(serverID: "remote-owner", epoch: "remote-epoch")
    let sshGit = GitOwnerFixture(
      identity: identity, file: "a.txt",
      ssh: ServerSSHGitConnection(
        resource: OwnerPaneService.persistedResource(owner: identity),
        sessionID: OwnerPaneService.helperID))
    let (_, viewer, graph) = try await viewerOfAnSSHFolder(git: sshGit)
    func live() -> Bool { graph.liveSSHContext(paneID: "nested-pane", tabID: "files-tab") != nil }
    func changed() -> [String]? {
      graph.git?.store.model(for: "files-tab")?.state.resolvedContext?.snapshot?.workingTree
        .changedFiles.map(\.path)
    }
    func found() -> [String] {
      graph.files.tree.presentation().searchSnapshot?.results.map(\.record.absolutePath) ?? []
    }
    run("workspace_tab.toggle_git_sidebar", in: graph)
    try await waitForFiles { changed() == ["a.txt"] }
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { !self.names("/repo", in: graph).isEmpty }
    let listed = names("/repo", in: graph)
    let search = try XCTUnwrap(graph.files.tree.presentation().searchSnapshot?.identity)
    graph.files.tree.updateSearch(FileSearchQuery(rawText: "notes"), identity: search)
    try await waitForFiles { found() == ["/repo/notes.txt"] }

    viewer.remoteServers.activateLocal()
    try await Task.sleep(for: .milliseconds(30))
    switchBack(viewer, to: graph)
    XCTAssertFalse(live())
    for _ in 0..<200 where !live() {
      XCTAssertEqual(names("/repo", in: graph), listed)
      XCTAssertEqual(found(), ["/repo/notes.txt"])
      XCTAssertEqual(changed(), ["a.txt"])
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(live())
    for _ in 0..<50 {
      XCTAssertEqual(names("/repo", in: graph), listed)
      XCTAssertEqual(found(), ["/repo/notes.txt"])
      XCTAssertEqual(changed(), ["a.txt"])
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertNil(graph.files.tree.presentation().compactFailure)
    XCTAssertEqual(graph.git?.store.model(for: "files-tab")?.isRetargeting, false)
  }

  func testForwardedFilesPanelIsRememberedAcrossLeavingAndReturning() async throws {
    let layout = try Self.twoFolderRows()
    let owner = FilesOwnerFixture(replies: [.layout("remote", layout)], files: Self.folderFiles)
    let restarted = FilesOwnerFixture(
      replies: [.layout("updated", layout)],
      identity: .init(serverID: owner.identity.serverID, epoch: "updated-run"),
      files: Self.folderFiles)
    await owner.addDirectory("/repo/sub")
    await restarted.addDirectory("/repo/sub")
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    var (local, graph) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods,
      reconnect: (restarted, Self.fileMethods))
    run("workspace_tab.select", tab: "other-tab", in: graph)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    run("workspace_tab.select", tab: "files-tab", in: graph)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/repo", in: graph).contains("sub") }

    let model = try XCTUnwrap(graph.files.tree.store.model(for: "files-tab"))
    model.toggleExpansion("sub")
    await model.loadOpenedDirectory(path: "/repo/sub")
    graph.files.tree.select("sub/inner.txt")
    run("file_tree.toggle_dotfiles", in: graph)
    run("file_tree.toggle_noise", in: graph)
    try await waitForFiles {
      self.names("/repo", in: graph).contains(".hidden")
        && self.names("/repo/sub", in: graph) == ["inner.txt"]
    }

    enum Trip: CaseIterable { case thisMac, otherTab, hiddenPanel, reconnect }
    for trip in Trip.allCases {
      // A file added while away shows up only if the folder is listed again.
      let added = "new-\(trip).txt"
      let answering = trip == .reconnect ? restarted : owner
      let paths = ["/repo/" + added, "/repo/sub/" + added]
      switch trip {
      case .thisMac:
        local.remoteServers.activateLocal()
      case .otherTab:
        run("workspace_tab.select", tab: "other-tab", in: graph)
        try await waitForFiles { self.names("/other", in: graph) == ["b.txt"] }
      case .hiddenPanel:
        run("workspace_tab.toggle_files_sidebar", in: graph)
      case .reconnect:
        break
      }
      if trip == .thisMac {
        // The new watch gets the owner's first answer, which rereads the kept folders.
        await answering.notifyFileChange()
      } else if trip != .reconnect {
        try await waitForFiles { graph.files.tree.store.model(for: "files-tab") == nil }
      }
      for path in paths { await answering.addFile(path) }
      switch trip {
      case .thisMac:
        switchBack(local, to: graph)
      case .otherTab:
        run("workspace_tab.select", tab: "files-tab", in: graph)
      case .hiddenPanel:
        run("workspace_tab.toggle_files_sidebar", in: graph)
      case .reconnect:
        let servers = local.remoteServers
        let saved = try XCTUnwrap(servers.snapshot?.servers.first)
        servers.apply(try makeListing(restarted, id: saved.id), identity: viewer.identity)
        try await waitForFiles {
          servers.activeGraph?.handshake.cursor.identity == restarted.identity
        }
        graph = try XCTUnwrap(servers.activeGraph)
      }
      try await waitForFiles { self.names("/repo", in: graph).contains(added) }
      let state = graph.files.tree.presentation().state
      XCTAssertEqual(state.selectedEntryID, "sub/inner.txt", "\(trip)")
      XCTAssertEqual(state.expandedEntryIDs, ["sub"], "\(trip)")
      XCTAssertEqual(
        state.filters, FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true), "\(trip)")
      try await waitForFiles { self.names("/repo/sub", in: graph).contains(added) }
    }
  }

  func testForwardedFileSearchSurvivesAWorkspaceSwitch() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", try Self.twoFolderRows())], files: ["/repo/found.txt": "owner"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/repo", in: graph) == ["found.txt"] }
    func search() -> FileTreePanelSearchSnapshot? { graph.files.tree.presentation().searchSnapshot }
    func results() -> [String] { (search()?.results.map(\.record.absolutePath) ?? []).sorted() }
    let identity = try XCTUnwrap(search()?.identity)
    let query = FileSearchQuery(rawText: "found")
    graph.files.tree.updateSearch(query, identity: identity)
    try await waitForFiles { results() == ["/repo/found.txt"] }

    local.remoteServers.activateLocal()
    try await Task.sleep(for: .milliseconds(50))
    let requests = await owner.fileRequests
    await owner.addFile("/repo/found-later.txt")
    graph.files.reconcile()
    try await Task.sleep(for: .milliseconds(50))
    let hiddenRequests = await owner.fileRequests
    XCTAssertEqual(hiddenRequests, requests)

    switchBack(local, to: graph)
    XCTAssertEqual(results(), ["/repo/found.txt"], "The kept results show at once.")
    // The panel's field sends the query it was seeded with.
    graph.files.tree.updateSearch(query, identity: identity)
    XCTAssertEqual(results(), ["/repo/found.txt"], "The same query keeps its results.")
    try await waitForFiles { results() == ["/repo/found-later.txt", "/repo/found.txt"] }
  }

  func testServersWithTheSameIDsKeepTheirOwnPreviewsAndSearches() async throws {
    let layout = ServerSessionSnapshot(rows: try Self.workspaceRows())
    func server(_ name: String) -> FilesOwnerFixture {
      FilesOwnerFixture(
        replies: [.layout(name, layout), .mutation("preview")],
        identity: .init(serverID: name, epoch: name + "-run"),
        files: ["/repo/shared.txt": "from " + name, "/repo/match-" + name: name])
    }
    let first = server("first")
    let second = server("second")
    let (local, firstGraph) = try await makeRuntime(
      owner: first, methods: Self.fileMethods, reconnect: (second, Self.fileMethods))
    let servers = local.remoteServers
    let rows = [first, second].map { owner in
      [
        "id": UUID().uuidString, "profileID": UUID().uuidString, "displayName": "Owner",
        "installationID": owner.identity.serverID, "status": "connected",
        "endpoint": ["socketPath": "/fixture/owner.sock", "epoch": owner.identity.epoch],
      ] as [String: Any]
    }
    var listed = rows
    listed[0]["id"] = try XCTUnwrap(servers.snapshot?.servers.first).id.uuidString
    servers.apply(
      try JSONDecoder().decode(
        RemoteServersSnapshot.self,
        from: JSONSerialization.data(withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3], "servers": listed,
        ])), identity: .init(serverID: "viewer", epoch: "viewer-run"))
    try await waitForFiles { servers.connectedGraph(for: "second") != nil }
    let secondGraph = try XCTUnwrap(servers.connectedGraph(for: "second"))
    XCTAssertEqual(
      firstGraph.workspaceStore.selectedTabStore.selectedTabID,
      secondGraph.workspaceStore.selectedTabStore.selectedTabID)
    let secondPanes = secondGraph.standInPaneCreateServer()
    defer { withExtendedLifetime(secondPanes) {} }

    var previews: [String: PaneContentID] = [:]
    func text(_ graph: ForwardedWorkspaceGraph) -> String? {
      guard let id = previews[graph.serverID],
        case .text(let content) = graph.files.previews.model(for: id)?.content
      else { return nil }
      return content.text
    }
    func results(_ graph: ForwardedWorkspaceGraph) -> [String] {
      graph.files.tree.presentation().searchSnapshot?.results.map(\.record.absolutePath) ?? []
    }
    for graph in [firstGraph, secondGraph] {
      switchBack(local, to: graph)
      run("workspace_tab.toggle_files_sidebar", in: graph)
      try await waitForFiles { !self.names("/repo", in: graph).isEmpty }
      let identity = try XCTUnwrap(graph.files.tree.presentation().searchSnapshot?.identity)
      graph.files.tree.updateSearch(FileSearchQuery(rawText: "match"), identity: identity)
      try await waitForFiles { results(graph) == ["/repo/match-" + graph.serverID] }
      let open = ActionRequest(
        id: "file_preview.open",
        payload: ["path": .string("/repo/shared.txt"), "root_path": .string("/repo")])
      guard case .succeeded = graph.dispatch(open) else { return XCTFail("Could not open") }
      let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
      previews[graph.serverID] = preview.id
      try await waitForFiles { text(graph) == "from " + graph.serverID }
    }

    for graph in [firstGraph, secondGraph] {
      switchBack(local, to: graph)
      XCTAssertEqual(text(graph), "from " + graph.serverID)
      XCTAssertEqual(results(graph), ["/repo/match-" + graph.serverID])
    }
  }

  func testForwardedTreesStartFromTheViewersFiltersAndKeepToggledOnes() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", try Self.twoFolderRows())], files: Self.folderFiles)
    await owner.addDirectory("/repo/sub")
    var files = IbudoConfig.Files(showDotfiles: true, showNoise: true)
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, configurationProvider: { filesConfiguration(files) })
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/repo", in: graph).contains(".hidden") }
    XCTAssertEqual(
      graph.files.tree.presentation().state.filters,
      FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true))
    run("file_tree.toggle_dotfiles", in: graph)

    // A change reaches trees made after it.
    files = IbudoConfig.Files(showDotfiles: true)
    run("workspace_tab.select", tab: "other-tab", in: graph)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/other", in: graph) == ["b.txt"] }
    XCTAssertEqual(
      graph.files.tree.presentation().state.filters, FileTreeFilters(showHiddenDotfiles: true))

    run("workspace_tab.select", tab: "files-tab", in: graph)
    try await waitForFiles { self.names("/repo", in: graph).contains("sub") }
    XCTAssertEqual(
      graph.files.tree.presentation().state.filters, FileTreeFilters(showStaticNoise: true))
  }

  func testForwardedTreesFollowTheViewersNoiseNames() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", try Self.twoFolderRows())],
      files: ["/repo/kept.txt": "owner", "/repo/node_modules": "owner", "/repo/secret": "owner"])
    var files = IbudoConfig.Files(noise: ["secret"])
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, configurationProvider: { filesConfiguration(files) })
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/repo", in: graph) == ["kept.txt", "node_modules"] }

    files = IbudoConfig.Files(noise: ["kept.txt"])
    local.applyNoiseNames()

    try await waitForFiles { self.names("/repo", in: graph) == ["node_modules", "secret"] }

    // A hidden Mac reads nothing, and catches up when shown.
    local.remoteServers.activateLocal()
    try await Task.sleep(for: .milliseconds(50))
    let requests = await owner.fileRequests
    files = IbudoConfig.Files(noise: ["secret"])
    local.applyNoiseNames()
    try await Task.sleep(for: .milliseconds(50))
    let hiddenRequests = await owner.fileRequests
    XCTAssertEqual(hiddenRequests, requests)
    switchBack(local, to: graph)
    try await waitForFiles { self.names("/repo", in: graph) == ["kept.txt", "node_modules"] }
  }

  func testNoiseNamesChangedOfflineLeaveTheRowsOnScreen() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", try Self.twoFolderRows())], files: Self.folderFiles)
    await owner.addDirectory("/repo/sub")
    var files = IbudoConfig.Files(noise: [])
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, configurationProvider: { filesConfiguration(files) })
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/repo", in: graph).contains("sub") }
    let model = try XCTUnwrap(graph.files.tree.store.model(for: "files-tab"))
    model.toggleExpansion("sub")
    await model.loadOpenedDirectory(path: "/repo/sub")
    XCTAssertEqual(names("/repo/sub", in: graph), ["inner.txt"])

    graph.suspend()
    files = IbudoConfig.Files(noise: ["inner.txt"])
    local.applyNoiseNames()

    XCTAssertEqual(names("/repo/sub", in: graph), ["inner.txt"])
  }

  func testAClosedTabIsForgotten() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", try Self.twoFolderRows())], files: Self.folderFiles)
    let (_, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    run("workspace_tab.select", tab: "other-tab", in: graph)
    run("workspace_tab.toggle_files_sidebar", in: graph)
    try await waitForFiles { self.names("/other", in: graph) == ["b.txt"] }
    run("workspace_tab.select", tab: "files-tab", in: graph)
    try await waitForFiles { graph.files.tree.store.model(for: "files-tab") != nil }
    XCTAssertEqual(Set(graph.fileTreePanelMemory.tabs.keys), ["files-tab", "other-tab"])
    // A hidden panel forgets closed tabs too.
    run("workspace_tab.toggle_files_sidebar", in: graph)
    _ = graph.workspaceStore.selectedTabStore.closeTab("other-tab")
    graph.files.reconcile()
    XCTAssertEqual(Set(graph.fileTreePanelMemory.tabs.keys), ["files-tab"])

    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab"))
    await local.reconcileFileTreeRuntimes()
    guard case .created("tab-2") = local.workspaceTabStore.createTab() else {
      return XCTFail("Expected tab-2 creation")
    }
    await local.reconcileFileTreeRuntimes()
    XCTAssertEqual(Set(local.fileTreeRuntimeStore.panelMemory.tabs.keys), ["tab-1", "tab-2"])
    _ = local.workspaceTabStore.closeTab("tab-2")
    await local.reconcileFileTreeRuntimes()
    XCTAssertEqual(Set(local.fileTreeRuntimeStore.panelMemory.tabs.keys), ["tab-1"])
  }
}
