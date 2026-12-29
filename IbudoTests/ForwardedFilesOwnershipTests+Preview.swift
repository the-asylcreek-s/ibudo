import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

/// Forwarded File Preview: owner reads, live watching of visible previews, and state kept across tabs.
extension ForwardedFilesOwnershipTests {
  func testRemoteOnlyFilePreviewUsesTheOwner() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("files"), .mutation("preview"),
      ], files: ["/repo/owner-only.txt": "owner bytes"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods)
    _ = try XCTUnwrap(remote.selectedSurface())
    let shown = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: remote.actionContext())
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows
        .contains { $0.entry.absolutePath == "/repo/owner-only.txt" }
    }
    let identity = try XCTUnwrap(local.fileTreePanelPresentation().searchSnapshot?.identity)
    let state = FileTreePanelViewState(searchQuery: "owner-only")
    func panel() -> FileTreePanelModel {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation())
    }
    local.updateFileTreePanelSearchQuery(state.searchQueryRequest(model: panel()), expectedIdentity: identity)
    try await waitForFiles { !panel().visibleSearchRows(for: state).isEmpty }
    let row = try XCTUnwrap(panel().visibleSearchRows(for: state).first)
    let result = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      panel().primaryOpenRequest(for: row), context: local.activeActionContext(focusedWindowID: "main-window"),
      runtime: local.commandRoutingRuntime, source: "workspace_tab_strip")
    guard case .succeeded = result else { return XCTFail("Owner preview refused: \(result)") }
    _ = try await openedPreview(in: remote.workspaceStore.selectedTabStore)
    let tab = try XCTUnwrap(remote.workspaceStore.selectedTabStore.selectedTab)
    XCTAssertEqual(
      tab.paneContents.compactMap { $0.filePreviewContext?.location.path },
      ["/repo/owner-only.txt"])
    let readAndWatch = try await owner.waitForRequests(["files.read", "files.watch"])
    XCTAssertTrue(readAndWatch)
    local.remoteServers.activateLocal()
    let cancelled = try await owner.waitForWatchCancellation()
    XCTAssertTrue(cancelled)
    let viewerRequests = await viewer.fileRequests.count
    XCTAssertEqual(viewerRequests, 0)
  }

  func testOwnerPreviewIsKeptAcrossAWorkspaceSwitchAndRefreshedOnReturn() async throws {
    let path = "/repo/kept.txt"
    let layout = ServerSessionSnapshot(rows: try Self.workspaceRows())
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", layout), .mutation("preview")], files: [path: "before"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    await owner.notifyFileChange()
    let open = ActionRequest(
      id: "file_preview.open", payload: ["path": .string(path), "root_path": .string("/repo")])
    guard case .succeeded = graph.dispatch(open) else {
      return XCTFail("Could not open the owner preview")
    }
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    func text() -> String? {
      let shown = graph.files.previews.model(for: preview.id)?.content
      guard case .text(let content) = shown else { return nil }
      return content.text
    }
    try await waitForFiles { text() == "before" }
    let watching = try await owner.waitForRequests(["files.watch"])
    XCTAssertTrue(watching)

    local.remoteServers.activateLocal()
    let cancelled = try await owner.waitForWatchCancellation()
    XCTAssertTrue(cancelled)
    XCTAssertEqual(text(), "before")
    let requests = await owner.fileRequests
    // What a layout batch from the owner runs while the Mac is hidden.
    graph.files.reconcile()
    await owner.changeFile(path, to: "after")
    try await Task.sleep(for: .milliseconds(50))
    let hiddenRequests = await owner.fileRequests
    XCTAssertEqual(hiddenRequests, requests)
    XCTAssertEqual(text(), "before")

    switchBack(local, to: graph)
    XCTAssertEqual(text(), "before", "The kept preview shows at once.")
    try await waitForFiles { text() == "after" }
  }

  func testOwnerSSHPreviewIsKeptAcrossAWorkspaceSwitchAndRefreshedOnReturn() async throws {
    let root = "/repo"
    let (owner, ssh, _) = try nestedToolOwner(reportsCWD: true, otherSplit: true, previewRoot: root)
    await ssh.allowCapturedFileReads(root: root)
    let methods = Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
    let (local, graph) = try await makeRuntime(owner: owner, methods: methods)
    let paneID: PaneContentID = "ssh-preview"
    func text() -> String? {
      let shown = graph.files.previews.model(for: paneID)?.content
      guard case .text(let content) = shown else { return nil }
      return content.text
    }
    func reads() async -> Int { await ssh.fileRequests.filter { $0.hasPrefix("fs.read") }.count }
    try await waitForFiles { text() == "owner preview" }

    local.remoteServers.activateLocal()
    XCTAssertEqual(text(), "owner preview")
    try await Task.sleep(for: .milliseconds(50))
    let readsWhileHidden = await reads()
    graph.files.reconcile()
    try await Task.sleep(for: .milliseconds(50))
    let readsAfterLayout = await reads()
    XCTAssertEqual(readsAfterLayout, readsWhileHidden)

    switchBack(local, to: graph)
    XCTAssertEqual(text(), "owner preview", "The kept preview shows at once.")
    for _ in 0..<200 {
      if await reads() > readsWhileHidden { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let readsAfterReturn = await reads()
    XCTAssertGreaterThan(readsAfterReturn, readsWhileHidden, "The kept preview is read again.")
    try await waitForFiles { text() == "owner preview" }
  }

  func switchBack(_ local: IbudoRuntime, to graph: ForwardedWorkspaceGraph) {
    let workspace = graph.workspaceStore.selectedWorkspaceID.rawValue
    let selection = local.remoteServers.dispatchSwitcherAction(
      .select(.init(serverID: graph.serverID, resourceID: workspace)), confirmation: .none)
    guard case .succeeded = selection else { return XCTFail("Could not switch back: \(selection)") }
  }

  func testOwnerPreviewWatchKeepsReloadingWhileFocusMovesAndStopsWhenAnotherTabIsSelected() async throws {
    let path = "/repo/watch.txt"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true))),
        .mutation("preview"),
      ],
      files: [path: "before"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer bytes"])
    let (_, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: Self.fileMethods)
    await owner.notifyFileChange()
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string(path), "root_path": .string("/repo"),
    ])) else { return XCTFail("Could not open the owner preview") }
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    let preview = try await openedPreview(in: store)
    func text() -> String? {
      guard case .text(let content) = graph.files.previews.model(for: preview.id)?.content else { return nil }
      return content.text
    }
    try await waitForFiles { text() == "before" }
    let watching = try await owner.waitForRequests(["files.watch"])
    XCTAssertTrue(watching)

    _ = graph.claimFocus("other-terminal", in: tabID)
    let tab = try XCTUnwrap(store.selectedTab)
    XCTAssertTrue(tab.isPaneVisible(preview.id) && tab.isPaneVisible("other-terminal"))
    await owner.changeFile(path, to: "changed beside the focused terminal")
    try await waitForFiles { text() == "changed beside the focused terminal" }

    guard case .created = store.createTab() else { return XCTFail("Could not create another tab") }
    graph.files.reconcile()
    let cancelled = try await owner.waitForWatchCancellation()
    XCTAssertTrue(cancelled)
  }

  func testOwnerPreviewWatchReloadsFileAndStopsWhenAnotherContentIsSelectedInItsSlot() async throws {
    let path = "/repo/watch.txt"
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("preview")],
      files: [path: "before"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer bytes"])
    let (_, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: Self.fileMethods)
    await owner.notifyFileChange()
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string(path), "root_path": .string("/repo"),
    ])) else { return XCTFail("Could not open the owner preview") }
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    func text() -> String? {
      guard case .text(let content) = graph.files.previews.model(for: preview.id)?.content else { return nil }
      return content.text
    }
    try await waitForFiles { text() == "before" }
    let watching = try await owner.waitForRequests(["files.watch"])
    XCTAssertTrue(watching)
    for _ in 0..<200 {
      if await owner.watchedFiles.count >= 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let watched = await owner.watchedFiles
    XCTAssertEqual(watched, [path, path])
    await owner.changeFile(path, to: "owner changed")
    try await waitForFiles { text() == "owner changed" }
    await owner.pausePreviewRead()
    await owner.changeFile(path, to: "never displayed")
    for _ in 0..<200 {
      if await owner.isPreviewReadPaused { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let reading = await owner.isPreviewReadPaused
    XCTAssertTrue(reading)
    _ = graph.claimFocus("files-terminal", in: tabID)
    let cancelled = try await owner.waitForWatchCancellation()
    XCTAssertTrue(cancelled)
    await owner.resumeRequests()
    let model = try XCTUnwrap(graph.files.previews.model(for: preview.id))
    try await waitForFiles { model.hasLoadedContent }
    XCTAssertEqual(text(), "owner changed")
    let viewerReads = await viewer.fileRequests
    XCTAssertTrue(viewerReads.isEmpty)
  }

  func testPreviewShownAgainInItsSlotRefreshesWhatChangedWhileItWasHidden() async throws {
    let path = "/repo/watch.txt"
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("preview")],
      files: [path: "before"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer bytes"])
    let (_, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: Self.fileMethods)
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string(path), "root_path": .string("/repo"),
    ])) else { return XCTFail("Could not open the owner preview") }
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    let preview = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    func text() -> String? {
      guard case .text(let content) = graph.files.previews.model(for: preview.id)?.content else { return nil }
      return content.text
    }
    try await waitForFiles { text() == "before" }
    _ = graph.claimFocus("files-terminal", in: tabID)
    let cancelled = try await owner.waitForWatchCancellation()
    XCTAssertTrue(cancelled)
    await owner.changeFile(path, to: "changed while hidden")

    _ = graph.claimFocus(preview.id, in: tabID)
    try await waitForFiles { text() == "changed while hidden" }
  }

  func testReturningToATabDoesNotRereadAPreviewHiddenInItsSlot() async throws {
    let path = "/repo/README.md"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())),
        .mutation("open"),
      ],
      files: [path: "before"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer"])
    let (_, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: Self.fileMethods)
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    let hiddenBehind = try XCTUnwrap(store.selectedTab?.focusState.selectedPaneContentID)
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string(path), "root_path": .string("/repo"),
    ])) else { return XCTFail("Owner preview did not open") }
    let preview = try await openedPreview(in: store)
    func text() -> String? {
      guard case .text(let content) = graph.files.previews.model(for: preview.id)?.content else { return nil }
      return content.text
    }
    try await waitForFiles { text() == "before" }
    _ = graph.claimFocus(hiddenBehind, in: tabID)
    XCTAssertEqual(store.selectedTab?.isPaneVisible(preview.id), false)
    func select(_ id: WorkspaceTabID) {
      guard case .succeeded = graph.dispatch(
        .init(id: "workspace_tab.select", payload: ["workspace_tab_id": .string(id.rawValue)]))
      else { return XCTFail("Could not select \(id)") }
    }
    select("tab-b")
    await owner.changeFile(path, to: "changed while hidden")
    await owner.pausePreviewRead()
    select(tabID)
    // A read of the hidden preview would be held at the owner.
    try await Task.sleep(for: .milliseconds(100))
    let reread = await owner.isPreviewReadPaused
    XCTAssertFalse(reread)
    await owner.resumeRequests()
    XCTAssertEqual(text(), "before")

    _ = graph.claimFocus(preview.id, in: tabID)
    try await waitForFiles { text() == "changed while hidden" }
  }

  func testSwitchingTabsKeepsAPreviewsContentAndPresentationAndRefreshesWhatChangedMeanwhile() async throws {
    let path = "/repo/README.md"
    let otherPath = "/repo/NOTES.md"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())),
        .mutation("open"),
      ],
      files: [path: "owner contents", otherPath: "other contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer"])
    let (_, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: Self.fileMethods)
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    func open(_ file: String) async throws -> PaneContentRecord {
      guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
        "path": .string(file), "root_path": .string("/repo"),
      ])) else {
        XCTFail("Owner preview did not open")
        throw CancellationError()
      }
      var opened: PaneContentRecord?
      try await waitForFiles {
        opened = store.selectedTab?.paneContents.first {
          $0.filePreviewContext?.location.local?.path == file
        }
        return opened != nil
      }
      return try XCTUnwrap(opened)
    }
    let pane = try await open(path)
    let model = try XCTUnwrap(graph.files.previews.model(for: pane.id))
    try await waitForFiles { model.hasLoadedContent }
    let otherPane = try await open(otherPath)
    XCTAssertNotEqual(otherPane.id, pane.id)
    let otherModel = try XCTUnwrap(graph.files.previews.model(for: otherPane.id))
    try await waitForFiles { otherModel.hasLoadedContent }
    model.textPresentationMode = .renderedMarkdown
    model.wrapsTextLines = true
    let contentID = try XCTUnwrap(model.contentID)
    func text(_ model: FilePreviewRuntimeModel) -> String? {
      guard case .text(let content) = model.content else { return nil }
      return content.text
    }

    func select(_ id: WorkspaceTabID) {
      guard case .succeeded = graph.dispatch(
        .init(id: "workspace_tab.select", payload: ["workspace_tab_id": .string(id.rawValue)]))
      else { return XCTFail("Could not select \(id)") }
    }
    select("tab-b")
    XCTAssertTrue(graph.files.previews.model(for: pane.id) === model)
    XCTAssertEqual(model.presentedResolution, .text(.complete))
    XCTAssertEqual(text(model), "owner contents")

    await owner.changeFile(path, to: "owner contents, longer than before")
    await owner.changeFile(otherPath, to: "other contents, longer than before")
    await owner.pausePreviewRead()
    select(tabID)
    let refreshing = await owner.waitForPausedPreviewRead()
    XCTAssertTrue(refreshing)
    // The first refresh's new size reaches the pane record before the rest have run.
    var resized = try XCTUnwrap(store.selectedTab?.paneContents.first { $0.id == pane.id })
    resized.filePreviewContext?.metadata = FilePreviewPersistedMetadata(
      displayName: "README.md", detectedType: .text, byteCount: 34)
    store.replacePaneContent(pane.id, with: resized, in: tabID)
    graph.files.reconcile()
    await owner.resumeRequests()
    // The first preview sits behind the second in their slot: only the shown one is read on return.
    XCTAssertEqual(store.selectedTab?.isPaneVisible(pane.id), false)
    try await waitForFiles { text(otherModel) == "other contents, longer than before" }
    XCTAssertEqual(text(model), "owner contents")
    _ = graph.claimFocus(pane.id, in: tabID)
    try await waitForFiles { text(model) == "owner contents, longer than before" }
    XCTAssertTrue(graph.files.previews.model(for: pane.id) === model)
    XCTAssertEqual(model.contentID, contentID)
    XCTAssertEqual(model.textPresentationMode, .renderedMarkdown)
    XCTAssertTrue(model.wrapsTextLines)

    _ = store.closePaneContent(pane.id, in: tabID)
    graph.files.reconcile()
    try await waitForFiles { graph.files.previews.model(for: pane.id) == nil }
    XCTAssertTrue(model.isClosed)
  }

  func testForwardedPreviewsStartFromTheViewersFilesSettings() async throws {
    let path = "/repo/README.md"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("open"),
      ],
      files: [path: "# Title"])
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods,
      configurationProvider: {
        filesConfiguration(.init(previewWrapLines: true, previewMarkdown: .rendered))
      })
    let open = ActionRequest(
      id: "file_preview.open", payload: ["path": .string(path), "root_path": .string("/repo")])
    guard case .succeeded = graph.dispatch(open) else {
      return XCTFail("Owner preview did not open")
    }
    let pane = try await openedPreview(in: graph.workspaceStore.selectedTabStore)
    let previews = graph.files.previews
    try await waitForFiles { previews.model(for: pane.id) != nil }
    XCTAssertEqual(previews.model(for: pane.id)?.textPresentationMode, .renderedMarkdown)
    XCTAssertEqual(previews.model(for: pane.id)?.wrapsTextLines, true)

    previews.requestReveal(line: 1, in: pane.id)
    XCTAssertEqual(previews.model(for: pane.id)?.textPresentationMode, .source)

    previews.removeAll()
    previews.requestReveal(line: 1, in: pane.id)
    XCTAssertEqual(previews.textPresentation(for: pane.id, path: path).mode, .source)
    await previews.reconcile(workspaceStore: graph.workspaceStore)
    XCTAssertEqual(previews.model(for: pane.id)?.textPresentationMode, .source)
  }

  // A preview keeps reading through its SSH pane when that pane is in another tab.

  func testAnSSHPreviewTakesCommentsWhenItsSSHPaneIsInAnotherTab() async throws {
    let (owner, ssh, _) = try nestedToolOwner(
      reportsCWD: true, previewRoot: "/repo", initialOtherTab: true, previewInInitialTab: true)
    await ssh.allowCapturedFileReads(root: "/repo")
    await ssh.reportFileSearchCWD("/repo")
    let client = ServerServiceClient(transport: owner)
    let snapshot = try await ServerSessionService(client: client, identity: owner.identity).read().value
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/local-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: snapshot.snapshot.storageRows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    defer { runtime.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations() }
    let store = runtime.workspaceTabStore
    runtime.terminalRuntimeBootstrap.prepareRestoredManagedSSH(in: store)
    try await waitForFiles {
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state == .ready
        && runtime.refreshedTerminalLikeContext(paneID: "nested-pane", tabID: "files-tab")?.remoteCWD
          == "/repo"
    }
    _ = runtime.paneCreateServer
    await runtime.reconcileFilePreviewRuntimes()
    let bridge = FilePreviewSourceCommentRuntimeBridge(
      workspaceStore: runtime.workspaceStore, runtimeStore: runtime.filePreviewRuntimeStore,
      refreshWorkspaceProjection: {})

    try await checkSSHComments(
      in: runtime.filePreviewRuntimeStore, actions: bridge.actions,
      stored: { store.selectedTabComposerState?.composerDraft.sourceComments ?? [] },
      open: {
        openWorkspaceTabComposerSourceComment(
          tabID: "initial-tab", commentID: $0, runtime: runtime, projection: nil)
      },
      closeConnection: {
        await ssh.simulateClosedConnection()
        try await self.waitForFiles {
          runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state != .ready
        }
      })
  }

  func testAForwardedSSHPreviewTakesCommentsWhenItsSSHPaneIsInAnotherTab() async throws {
    let (owner, ssh, _) = try nestedToolOwner(
      reportsCWD: true, previewRoot: "/repo", initialOtherTab: true, previewInInitialTab: true)
    await ssh.allowCapturedFileReads(root: "/repo")
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods.union(ServerComposerService.methods)
        .union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTabID, "initial-tab")

    try await checkSSHComments(
      in: graph.files.previews, actions: graph.files.commentBridge.actions,
      stored: { graph.composerProjection(for: "initial-tab")?.composerDraft.sourceComments ?? [] },
      open: { graph.openComposerSourceComment($0, tabID: "initial-tab") },
      closeConnection: {
        await ssh.simulateClosedConnection()
        try await self.waitForFiles {
          graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: "nested-pane")?.state != .ready
        }
      })
  }

  private func checkSSHComments(
    in previews: FilePreviewRuntimeStore, actions: FilePreviewSourceCommentActions,
    stored: @escaping () -> [ComposerSourceComment],
    open: (ComposerSourceCommentID) -> ComposerActionUpdateResult,
    closeConnection: () async throws -> Void
  ) async throws {
    try await waitForFiles { previews.model(for: "ssh-preview")?.hasLoadedContent == true }
    let model = try XCTUnwrap(previews.model(for: "ssh-preview"))
    let location = try XCTUnwrap(model.context.location.remote)
    let target = try XCTUnwrap(previews.remoteRuntime?.commentTarget(for: location))
    let add = FilePreviewSourceCommentAddRequest(
      workspaceTabID: "initial-tab", paneContentID: "ssh-preview", location: .remote(location),
      remoteTarget: target, previewContentID: model.contentID,
      lineRange: try .init(startLine: 1, endLine: 1), selectedText: "owner preview",
      commentText: "Note")
    let added = await actions.add(add)
    XCTAssertEqual(added, .updated)
    try await waitForFiles { stored().count == 1 }
    let comment = try XCTUnwrap(stored().first)

    // As after a relaunch, when no preview has read the file yet.
    previews.remoteRuntime?.retainLocations([])
    XCTAssertEqual(open(comment.id), .updated)

    let edited = await actions.update(
      .init(
        workspaceTabID: "initial-tab", paneContentID: "ssh-preview", location: .remote(location),
        remoteTarget: target, previewContentID: model.contentID, commentID: comment.id,
        commentText: "Edited"))
    XCTAssertEqual(edited, .updated)
    try await waitForFiles { stored().first?.commentText == "Edited" }
    let deleted = await actions.delete(
      .init(
        workspaceTabID: "initial-tab", paneContentID: "ssh-preview", location: .remote(location),
        remoteTarget: target, previewContentID: model.contentID, commentID: comment.id))
    XCTAssertEqual(deleted, .updated)
    try await waitForFiles { stored().isEmpty }

    let again = await actions.add(add)
    XCTAssertEqual(again, .updated)
    try await waitForFiles { stored().count == 1 }
    try await closeConnection()
    let late = await actions.add(add)
    XCTAssertEqual(late, .stalePreview)
    XCTAssertEqual(
      open(try XCTUnwrap(stored().first).id), .unavailable(ComposerCommentActionHandlers.missingSource))
  }
}
