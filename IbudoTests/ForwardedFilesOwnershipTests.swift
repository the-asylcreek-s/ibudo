import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import Observation
import os
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
final class ForwardedFilesOwnershipTests: XCTestCase {
  override func setUp() {
    super.setUp()
    ComposerCommentObserver.retryDelayForTesting = .milliseconds(10)
    FileWatchRefreshCoordinator.defaultThrottleForTesting = .milliseconds(15)
    ForwardedToolsRuntime.retryDelayForTesting = .milliseconds(10)
  }

  override func tearDown() {
    ComposerCommentObserver.retryDelayForTesting = nil
    FileWatchRefreshCoordinator.defaultThrottleForTesting = nil
    ForwardedToolsRuntime.retryDelayForTesting = nil
    super.tearDown()
  }

  /// Answers the `pane.create` of the graph `makeRuntime` made last.
  var paneServer: PaneCreateServer?
  /// Where the runtime `makeRuntime` builds copies to, unless the test needs the system one.
  lazy var pasteboard = makeTestPasteboard()
  static var fileMethods: Set<String> {
    let files: Set<String> = [
      "files.list", "files.page", "files.index.open", "files.index.changes", "files.watch", "files.stat",
      "files.read",
    ]
    return files.union(ForwardedFilesRuntime.sshSearchMethods)
  }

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

  func testSwitchingTabsKeepsAPreviewsContentAndPresentation() async throws {
    let path = "/repo/README.md"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())),
        .mutation("open"),
      ],
      files: [path: "owner contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer"])
    let (_, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: Self.fileMethods)
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string(path), "root_path": .string("/repo"),
    ])) else { return XCTFail("Owner preview did not open") }
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    let pane = try await openedPreview(in: store)
    let model = try XCTUnwrap(graph.files.previews.model(for: pane.id))
    try await waitForFiles { model.hasLoadedContent }
    model.textPresentationMode = .renderedMarkdown
    model.wrapsTextLines = true
    let contentID = try XCTUnwrap(model.contentID)

    func select(_ id: WorkspaceTabID) {
      guard case .succeeded = graph.dispatch(
        .init(id: "workspace_tab.select", payload: ["workspace_tab_id": .string(id.rawValue)]))
      else { return XCTFail("Could not select \(id)") }
    }
    select("tab-b")
    XCTAssertTrue(graph.files.previews.model(for: pane.id) === model)
    XCTAssertEqual(model.presentedResolution, .text(.complete))

    select(tabID)
    try await waitForFiles { !model.isLoading && model.hasLoadedContent }
    XCTAssertTrue(graph.files.previews.model(for: pane.id) === model)
    XCTAssertEqual(model.contentID, contentID)
    XCTAssertEqual(model.textPresentationMode, .renderedMarkdown)
    XCTAssertTrue(model.wrapsTextLines)
    guard case .text(let content) = model.content else { return XCTFail("Expected kept text") }
    XCTAssertEqual(content.text, "owner contents")

    _ = store.closePaneContent(pane.id, in: tabID)
    graph.files.reconcile()
    try await waitForFiles { graph.files.previews.model(for: pane.id) == nil }
    XCTAssertTrue(model.isClosed)
  }

  func testOwnerFileCommentCaptureRevealAndRemoveUseForwardedFiles() async throws {
    let path = "/repo/README.md"
    let snapshot = ServerSessionSnapshot(rows: try Self.workspaceRows())
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", snapshot), .mutation("open"), .mutation("reopen")],
      files: [path: "owner contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"), files: [path: "viewer"])
    let (local, graph) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods.union(["composer.add", "composer.remove", "composer.update"]))
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string(path), "root_path": .string("/repo"),
    ])) else { return XCTFail("Owner preview did not open") }
    let store = graph.workspaceStore.selectedTabStore
    let tabID = store.selectedTabID
    let pane = try await openedPreview(in: store)
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: pane.id)?.content else { return false }
      return content.text == "owner contents"
    }
    let location = try XCTUnwrap(pane.filePreviewContext?.location)
    let bridge = graph.files.commentBridge
    let add = FilePreviewSourceCommentAddRequest(
      workspaceTabID: tabID, paneContentID: pane.id, location: location,
      previewContentID: graph.files.previews.model(for: pane.id)?.contentID,
      lineRange: try .init(startLine: 1, endLine: 1), selectedText: "owner contents", commentText: "Review")
    let added = await bridge.addSourceComment(add)
    XCTAssertEqual(added, .updated)
    let wireComments = await owner.composerAdds
    let comment = try XCTUnwrap(wireComments.first).sourceComment()
    XCTAssertEqual(comment.location, .ownerFile(try XCTUnwrap(location.local)))
    XCTAssertEqual(comment.selectedText, "owner contents")
    XCTAssertTrue(store.selectedTabComposerState?.composerDraft.sourceComments.isEmpty == true)

    _ = store.addComposerSourceComment(comment, for: tabID)
    _ = store.closePaneContent(pane.id, in: tabID)
    let stale = await bridge.addSourceComment(add)
    XCTAssertEqual(stale, .stalePreview)
    XCTAssertEqual(graph.openComposerSourceComment(comment.id, tabID: tabID), .updated)
    let revealed = try await openedPreview(in: store)
    XCTAssertNotEqual(revealed.id, pane.id)
    try await waitForFiles {
      guard case .text(let content) = graph.files.previews.model(for: revealed.id)?.content else { return false }
      return content.text == "owner contents"
    }
    let editRequest = FilePreviewSourceCommentEditRequest(
      workspaceTabID: tabID, paneContentID: revealed.id, location: location,
      previewContentID: graph.files.previews.model(for: revealed.id)?.contentID,
      commentID: comment.id, commentText: "Reviewed")
    XCTAssertTrue(bridge.actions.canEdit)
    await owner.failNextComposerUpdate()
    let failedEdit = await bridge.updateSourceComment(editRequest)
    XCTAssertEqual(failedEdit, .failed)
    let edited = await bridge.updateSourceComment(editRequest)
    XCTAssertEqual(edited, .updated)
    let ownerUpdates = await owner.composerUpdates
    XCTAssertEqual(ownerUpdates, [[comment.id.rawValue, "Reviewed"], [comment.id.rawValue, "Reviewed"]])
    XCTAssertEqual(
      store.selectedTabComposerState?.composerDraft.sourceComments.first?.commentText, "Review")
    let removed = await bridge.deleteSourceComment(.init(
      workspaceTabID: tabID, paneContentID: revealed.id, location: location,
      previewContentID: graph.files.previews.model(for: revealed.id)?.contentID, commentID: comment.id))
    XCTAssertEqual(removed, .updated)
    let removals = await owner.composerRemovals
    XCTAssertEqual(removals, [[comment.id.rawValue]])
    let viewerRequests = await viewer.requests
    XCTAssertFalse(viewerRequests.contains { $0.hasPrefix("composer.") || $0.hasPrefix("files.") })
    local.remoteServers.activateLocal()
    XCTAssertNotEqual(graph.openComposerSourceComment(comment.id, tabID: tabID), .updated)
  }

  func testRemoteFilesIgnoreTheViewerDecoy() async throws {
    let rows = try Self.workspaceRows()
    let root = "/Users/asyl/ibd5-fixture/repo"
    let path = root + "/README.md"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: rows), resetCounter: 0)
      ],
      files: [path: "owner contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"),
      files: [path: "viewer"])
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods, liveLayout: true)
    // The owner keeps answering reads with its latest layout, as the server does.
    await owner.session.shareLayout(ServerSessionSnapshot(rows: rows), revision: "remote")
    let server = remote.standInPaneCreateServer()
    defer { withExtendedLifetime(server) {} }
    let invalidated = OSAllocatedUnfairLock(initialState: false)
    let filesOrigin = withObservationTracking {
      // The window captures the Files origin alongside the workspace switcher model.
      _ = remote.switcherModel
      return local.paletteWorkspaceIdentity
    } onChange: {
      invalidated.withLock { $0 = true }
    }
    let created = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      ActionRequest(id: "workspace_tab.create"),
      context: local.activeActionContext(focusedWindowID: "main-window"),
      runtime: local.commandRoutingRuntime, source: "workspace_tab_strip")
    guard case .succeeded = created else { return XCTFail("Tab creation refused: \(created)") }
    let firstTabID = remote.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      let tabs = remote.workspaceStore.selectedTabStore
      return tabs.tabs.count == 2 && tabs.selectedTabID != firstTabID
    }
    XCTAssertNotEqual(local.paletteWorkspaceIdentity, filesOrigin)
    _ = try XCTUnwrap(remote.selectedSurface())
    let paneID = try XCTUnwrap(remote.actionContext().selectedPane?.id)
    remote.terminalMetadata.applyServerMetadata(.init(terminal: [
      paneID.rawValue: try JSONDecoder().decode(
        ServerSessionService.TerminalMetadata.self,
        from: JSONSerialization.data(withJSONObject: ["cwd": root])),
    ]))
    let result = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: remote.actionContext())
    guard case .succeeded = result else { return XCTFail("Files refused: \(result)") }
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.count == 1
    }
    let row = try XCTUnwrap(
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.first)
    XCTAssertEqual(row.entry.byteSize, "owner contents".utf8.count)
    XCTAssertEqual(local.fileTreePanelPresentation().state.rootContext?.rootPath, root)
    let model = FileTreePanelModel(presentation: local.fileTreePanelPresentation())
    var state = FileTreePanelViewState()
    guard case .dispatch(let request) = state.primaryAction(rowID: row.id, model: model) else {
      return XCTFail("Click did not produce a preview request")
    }
    XCTAssertEqual(request, model.openPreviewRequest(for: row))
    let renderedFilesOrigin = invalidated.withLock { $0 } ? local.paletteWorkspaceIdentity : filesOrigin
    guard local.paletteWorkspaceIdentity == renderedFilesOrigin else {
      let ownerRequests = await owner.fileRequests
      XCTAssertFalse(ownerRequests.contains("files.stat"))
      return XCTFail("New tab's Files row is visible, but the window's Files origin is still the old tab")
    }
    await owner.session.enqueueReply(.mutation("preview"))
    let opened = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      request, context: local.activeActionContext(focusedWindowID: "main-window"),
      runtime: local.commandRoutingRuntime, source: "workspace_tab_strip")
    guard case .succeeded = opened else { return XCTFail("Preview refused: \(opened)") }
    let didStat = try await owner.waitForRequests(["files.stat"])
    XCTAssertTrue(didStat, "Preview click did not reach the owner's stat endpoint")
    try await waitForFiles {
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .contains { $0.kind == .filePreview } == true
    }
    let pane = try XCTUnwrap(
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .first { $0.kind == .filePreview })
    try await waitForFiles {
      guard case .text = remote.files.previews.model(for: pane.id)?.content else { return false }
      return true
    }
    guard case .text(let content) = remote.files.previews.model(for: pane.id)?.content else {
      return XCTFail("Preview did not display owner bytes")
    }
    XCTAssertEqual(content.text, "owner contents")
    let viewerRequests = await viewer.fileRequests
    XCTAssertTrue(viewerRequests.isEmpty)
  }

  func testRemotePaletteOpensOwnerFileFromTerminalPane() async throws {
    try await checkRemotePaletteOpensOwnerFile(from: .terminal)
  }

  func testRemotePaletteOpensOwnerFileFromPreviewPane() async throws {
    try await checkRemotePaletteOpensOwnerFile(from: .filePreview)
  }

  private func checkRemotePaletteOpensOwnerFile(from paneKind: PaneKind) async throws {
    let rows = try Self.workspaceRows()
    let path = "/repo/owner-needle.txt"
    let initialPath = "/repo/other.txt"
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")]
        + (paneKind == .filePreview ? [.mutation("second-preview")] : []),
      files: [path: "owner bytes", initialPath: "first preview"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods.subtracting(["files.list", "files.watch"]))
    _ = try XCTUnwrap(remote.selectedSurface())
    if paneKind == .filePreview {
      let initialOpen = remote.dispatch(
        ActionRequest(id: "file_preview.open", payload: ["path": .string(initialPath)]))
      XCTAssertEqual(initialOpen, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
      try await waitForFiles { remote.actionContext().selectedPane?.kind == .filePreview }
    }
    XCTAssertEqual(remote.actionContext().selectedPane?.kind, paneKind)
    let row = try await openOwnerFilePalette(local)
    XCTAssertEqual(row.primaryAction.payload?["path"], .string(path))
    XCTAssertEqual(
      Set(row.secondaryActions.compactMap(\.actionID)),
      ["file_tree.copy_path", "file_tree.copy_relative_path"])
    let palette = local.commandPaletteController
    palette.runSelected()
    guard palette.feedback == nil else { return XCTFail(palette.feedback ?? "") }
    XCTAssertFalse(palette.isOpen)
    // The owner opens the file asynchronously, and usage is recorded once that succeeds.
    let thisMacID = FileSearchRootSearchSource.usageID(
      for: try FileSearchRecord(rootPath: "/repo", absolutePath: path, kind: .file))
    XCTAssertEqual(row.usageID, RootSearchRow.scopedUsageID(thisMacID, toOwner: remote.serverID))
    try await waitForFiles { (try? local.commandUsageStore.usageEntry(actionID: row.usageID)) != nil }
    await local.waitForPendingCommandUsageWrites()
    // Under the owner's ID, so it neither reads nor feeds this Mac's own file history.
    XCTAssertNil(try local.commandUsageStore.usageEntry(actionID: thisMacID))
    try await waitForFiles {
      let tab = remote.workspaceStore.selectedTabStore.selectedTab
      let pane = tab?.paneContents.first { $0.filePreviewContext?.location.path == path }
      return pane != nil && tab?.focusState.selectedPaneContentID == pane?.id
    }
    let tab = try XCTUnwrap(remote.workspaceStore.selectedTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first { $0.filePreviewContext?.location.path == path })
    try await waitForFiles {
      guard case .text = remote.files.previews.model(for: pane.id)?.content else { return false }
      return true
    }
    guard case .text(let content) = remote.files.previews.model(for: pane.id)?.content else {
      return XCTFail("Preview did not display owner bytes")
    }
    XCTAssertEqual(content.text, "owner bytes")
    let viewerRequests = await viewer.fileRequests
    XCTAssertTrue(viewerRequests.isEmpty)
  }

  func testRemotePaletteCopiesOwnerPaths() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/nested/owner-needle.txt": "owner bytes"])
    let (local, _) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let palette = local.commandPaletteController
    for (action, path) in [
      ("Copy Path", "/repo/nested/owner-needle.txt"),
      ("Copy Relative Path", "nested/owner-needle.txt"),
    ] {
      _ = try await openOwnerFilePalette(local)
      palette.openActionList()
      XCTAssertTrue(palette.isActionListOpen)
      palette.updateActionListQuery(action)
      palette.runActionListSelected()
      if let feedback = palette.feedback {
        XCTFail("\(action) refused: \(feedback)")
        palette.close()
        continue
      }
      XCTAssertFalse(palette.isOpen)
      XCTAssertEqual(pasteboard.string(forType: .string), path)
    }
  }

  private func openOwnerFilePalette(_ local: IbudoRuntime) async throws -> RootSearchRow {
    let palette = local.commandPaletteController
    let open = local.actionDispatcher.dispatch(
      ActionRequest(id: "palette.scope.files"),
      context: local.activeActionContext(focusedWindowID: "main-window"))
    XCTAssertEqual(open, .succeeded(ActionDispatchReceipt(actionID: "palette.scope.files")))
    XCTAssertTrue(palette.isOpen)
    palette.updateQuery("owner-needle")
    await palette.waitForPendingSearchForTesting()
    return try XCTUnwrap(palette.flatRows.first { $0.kind == .file })
  }

  func testOldOwnerCannotOpenFilesOrPreviews() async throws {
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"))
    let (local, remote) = try await makeRuntime(
      viewer: viewer)
    let preview = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/decoy.txt")]),
      context: remote.actionContext())
    XCTAssertEqual(preview, .unavailable(ForwardedFilesRuntime.unavailable))
    let viewerRequests = await viewer.fileRequests.count
    XCTAssertEqual(viewerRequests, 0)
  }

  func testFilesSidebarRequiresListingAndRecoversIndependentlyOfSearch() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("old", ServerSessionSnapshot(rows: rows))])
    let newOwner = FilesOwnerFixture(
      replies: [.layout("new", ServerSessionSnapshot(rows: rows)), .mutation("files")],
      identity: .init(serverID: owner.identity.serverID, epoch: "updated-run"),
      files: ["/repo/only-on-owner.txt": "owner"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"),
      files: ["/repo/only-on-owner.txt": "viewer"])
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: ["files.list"],
      reconnect: (newOwner, ["files.list", "files.page", "files.stat"]))
    let dispatcher = local.actionDispatcher
    let palette = local.commandPaletteController
    let request = ActionRequest(id: "workspace_tab.toggle_files_sidebar")

    let context = remote.actionContext()
    let baseline = await owner.requests
    XCTAssertEqual(dispatcher.availability(request, context: context),
                   .unavailable(ForwardedFilesRuntime.unavailable))
    palette.open(context: context)
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.actionID == request.id })
    palette.close()
    for panel in ["files", "git", "ports", "activity", "snippets", "ssh"] {
      let toggle = ActionRequest(id: ActionID("workspace_tab.toggle_\(panel)_sidebar"))
      if case .unavailable = dispatcher.dispatch(toggle, context: context) {
        continue
      }
      XCTFail("Unsupported panel was offered: \(panel)")
    }
    let oldCalls = await owner.requests
    XCTAssertEqual(oldCalls, baseline)
    let localCalls = await viewer.requests
    XCTAssertEqual(localCalls, [])

    let servers = local.remoteServers
    let listing = try XCTUnwrap(servers.snapshot)
    let saved = try XCTUnwrap(listing.servers.first)
    servers.apply(try makeListing(newOwner, id: saved.id), identity: viewer.identity)
    try await waitForFiles {
      servers.connectedGraph(for: newOwner.identity.serverID)?.handshake.cursor.identity == newOwner.identity
    }
    let updated = try XCTUnwrap(servers.activeGraph)
    let updatedContext = updated.actionContext()
    XCTAssertEqual(dispatcher.availability(request, context: updatedContext), .available)
    palette.open(context: updatedContext)
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.contains { $0.actionID == request.id })
    palette.close()
    guard case .succeeded = dispatcher.dispatch(request, context: updatedContext) else {
      return XCTFail("Files toggle requires search on the updated owner")
    }
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.count == 1
    }
    let presentation = local.fileTreePanelPresentation()
    XCTAssertNil(presentation.searchSnapshot)
    XCTAssertFalse(presentation.allowsSearch)
    XCTAssertFalse(presentation.allowsPreview)
    let model = FileTreePanelModel(presentation: presentation)
    let row = try XCTUnwrap(model.visibleRows.first)
    XCTAssertEqual(row.entry.byteSize, "owner".utf8.count)
    let preview = dispatcher.dispatch(model.openPreviewRequest(for: row), context: updated.actionContext())
    XCTAssertEqual(preview, .unavailable(ForwardedFilesRuntime.unavailable))
    let updatedCalls = await newOwner.fileRequests
    XCTAssertEqual(updatedCalls, ["files.list"])
    let viewerCalls = await viewer.fileRequests
    XCTAssertEqual(viewerCalls, [])
  }

  func testSnippetListRemainsAvailableWithoutUpdateSelector() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"),
      snippetTitle: "Viewer snippet")
    let methods: Set<String> = [
      "changes.wait", "snippets.list", "snippets.read", "snippets.exchange.begin",
      "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status",
      "snippets.exchange.page", "snippets.exchange.release",
    ]
    let (local, graph) = try await makeRuntime(viewer: viewer, owner: owner, methods: methods)
    try await waitForFiles { local.snippets.map(\.title) == ["Owner snippet"] }
    let before = await owner.snippetRequests
    let request = ActionRequest(id: "snippet.update", payload: [
      "snippet_id": .string("same-snippet"), "title": .string("New title"), "body": .string("body"),
    ])
    let result = try await local.actionDispatcher.dispatchAsync(request, context: graph.actionContext())
    XCTAssertEqual(result, .unavailable(ForwardedWorkspacePanels.unavailable))
    let ownerCalls = await owner.snippetRequests
    let viewerCalls = await viewer.snippetRequests
    XCTAssertEqual(ownerCalls, before)
    XCTAssertEqual(viewerCalls, [])
    XCTAssertEqual(local.snippets.map(\.title), ["Owner snippet"])
  }

  func testOlderRemoteServerOpensSharedPickerWithCopyToThatServerDisabled() async throws {
    _ = NSApplication.shared
    let (viewer, graph) = try await makeRuntime()
    let context = graph.actionContext()
    let request = ActionRequest(id: "ssh.upload_files")
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.makeKeyAndOrderFront(nil)
    graph.terminalRuntimeRegistry.bindMainWindow(parent)
    defer { parent.orderOut(nil) }
    XCTAssertEqual(viewer.actionDispatcher.availability(request, context: context), .available)
    guard case .succeeded = viewer.actionDispatcher.dispatch(request, context: context)
    else { return XCTFail("The invoking server's method set blocked the shared picker") }
    let coordinator = try XCTUnwrap(viewer.uploadPickerCoordinator)
    try await waitForFiles { coordinator.model != nil }
    let model = try XCTUnwrap(coordinator.model)
    XCTAssertEqual(model.target.endpoint, .server(graph.serverID))
    XCTAssertEqual(
      model.endpoints[.server(graph.serverID)]?.disabledReason,
      "Update Ibudo on this server to copy files.")
    XCTAssertFalse(model.canUpload)
    await coordinator.shutdown()

    graph.suspend()
    let createTab = ActionRequest(id: "workspace_tab.create")
    let localTabCount = viewer.selectedWorkspaceTabStore.tabs.count
    let remoteTabCount = graph.workspaceStore.selectedTabStore.tabs.count
    XCTAssertEqual(
      viewer.actionDispatcher.availability(createTab, context: context),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    var messages: [String] = []
    let result = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      createTab, context: context, runtime: viewer.commandRoutingRuntime, source: "menu",
      showRemoteRefusal: { messages.append($0) })
    XCTAssertEqual(result, .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(messages, ["Remote server offline. Reconnect to change its layout."])
    XCTAssertEqual(viewer.selectedWorkspaceTabStore.tabs.count, localTabCount)
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.tabs.count, remoteTabCount)
  }

  func testRemotePreviewExternalActionsRefuseAtDispatch() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("preview")],
      files: ["/repo/decoy.txt": "owner"])
    let (local, remote) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods)
    let opened = local.actionDispatcher.dispatch(
      ActionRequest(id: "file_preview.open", payload: ["path": .string("/repo/decoy.txt")]),
      context: remote.actionContext())
    guard case .succeeded = opened else { return XCTFail("Preview refused: \(opened)") }
    let pane = try await openedPreview(in: remote.workspaceStore.selectedTabStore)
    for id: ActionID in ["file_preview.reveal_in_finder", "file_preview.open_externally"] {
      XCTAssertEqual(
        local.actionDispatcher.dispatch(
          ActionRequest(id: id, payload: ["pane_id": .string(pane.id.rawValue)]),
          context: remote.actionContext()), .unavailable(ForwardedWorkspaceGraph.unsupportedAction))
    }
    let withViewerPaths = FilePreviewExternalActions(
      modelLookup: remote.files.previews.model(for:), allowsViewerPaths: false,
      revealInFinder: { _ in
        XCTFail("Attempted a viewer reveal")
        return false
      },
      openExternally: { _ in
        XCTFail("Attempted a viewer open")
        return false
      })
    try await waitForFiles { remote.files.previews.model(for: pane.id) != nil }
    let target = FilePreviewPaneActionTarget(
      actionID: "file_preview.open_externally",
      paneID: pane.id.rawValue)
    guard case .unavailable = withViewerPaths.open(target),
      case .unavailable = withViewerPaths.reveal(target)
    else { return XCTFail("Preview external handler allowed a viewer path") }
  }
  func testSwitchDropsDelayedListingAndPalettePage() async throws {
    let rows = try Self.workspaceRows()
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: rows)), .mutation("files")],
      files: ["/repo/late-owner.txt": "owner"], paused: ["files.list", "files.page"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let shown = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: graph.actionContext())
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }
    let listingStarted = try await owner.waitForRequests(["files.list"])
    XCTAssertTrue(listingStarted)
    let identity = try XCTUnwrap(local.fileTreePanelPresentation().searchSnapshot?.identity)
    local.updateFileTreePanelSearchQuery(
      FileSearchQuery(rawText: "late-owner"), expectedIdentity: identity)
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext())
    palette.updateQuery("late-owner")
    let searchStarted = try await owner.waitForRequests(["files.page"])
    XCTAssertTrue(searchStarted)
    let ownerScans = await owner.fileRequests.filter { $0 == "files.index.open" }
    XCTAssertEqual(ownerScans.count, 1)
    local.remoteServers.activateLocal()
    await owner.resumeRequests()
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })
    XCTAssertNil(graph.files.tree.presentation().searchSnapshot)
    XCTAssertNil(graph.files.tree.presentation().state.rootContext)
    XCTAssertTrue(
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows.isEmpty)
  }

  /// With the Files panel closed, the owner's change feed keeps the palette's index current:
  /// reopening finds a new file without another scan.
  func testReopeningPaletteWithFilesClosedFindsOwnerChangesWithoutRescanning() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/matching-first.txt": "owner"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    defer { local.remoteServers.activateLocal() }
    let palette = local.commandPaletteController
    func fileTitles(_ query: String, reopening: Bool) async -> [String] {
      if reopening {
        palette.close()
        palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
      }
      palette.updateQuery(query)
      await palette.waitForPendingSearchForTesting()
      return palette.flatRows.filter { $0.kind == .file }.map(\.title)
    }
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    let first = await fileTitles("matching", reopening: false)
    XCTAssertEqual(first, ["matching-first.txt"])

    await owner.publishIndexChange(adding: ["/repo/matching-second.txt"])
    var found: [String] = []
    for _ in 0..<200 where found.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
      found = await fileTitles("matching-second", reopening: true)
    }
    XCTAssertEqual(found, ["matching-second.txt"])

    await owner.publishIndexChange(removing: ["/repo/matching-second.txt"])
    var remaining = ["matching-second.txt"]
    for _ in 0..<200 where !remaining.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
      remaining = await fileTitles("matching-second", reopening: true)
    }
    XCTAssertEqual(remaining, [])
    let requests = await owner.fileRequests
    XCTAssertEqual(requests.filter { $0 == "files.index.open" }.count, 1, "deltas never rescan")
  }

  func testReopeningPaletteRetriesFailedScanWhileFilesIsWatching() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/retry-owner.txt": "owner"], failFirstSearch: true)
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let shown = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"), context: graph.actionContext())
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }
    let watching = try await owner.waitForRequests(["files.watch"])
    XCTAssertTrue(watching)

    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("retry-owner")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })

    palette.close()
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("retry-owner")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.filter { $0.kind == .file }.map(\.title), ["retry-owner.txt"])
    let requests = await owner.fileRequests
    XCTAssertEqual(requests.filter { $0 == "files.index.open" }.count, 2)
  }

  func testOwnerDirectoryReportRetargetsFilesAndAnOpenPalette() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("directory")],
      files: ["/repo/needle-before.txt": "before", "/moved/needle-after.txt": "after"])
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, remoteAdapter: adapter)
    let shown = graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar"))
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows
        .map(\.entry.absolutePath) == ["/repo/needle-before.txt"]
    }
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("needle")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.filter { $0.kind == .file }.map(\.title), ["needle-before.txt"])

    graph.terminalMetadata.applyServerMetadata(.init(terminal: [
      "files-terminal": try JSONDecoder().decode(
        ServerSessionService.TerminalMetadata.self,
        from: JSONSerialization.data(withJSONObject: ["cwd": "/moved"])),
    ]))
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows
        .map(\.entry.absolutePath) == ["/moved/needle-after.txt"]
        && palette.flatRows.filter { $0.kind == .file }.map(\.title) == ["needle-after.txt"]
    }
  }

  func testQueuedPaletteEnterDoesNotOpenAFileFromTheNextDirectory() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/needle-before.txt": "before", "/moved/needle-after.txt": "after"],
      paused: ["files.page"])
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: Self.fileMethods, remoteAdapter: adapter)
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("needle")
    let scanStarted = try await owner.waitForRequests(["files.page"])
    XCTAssertTrue(scanStarted)
    palette.runSelected()

    graph.terminalMetadata.applyServerMetadata(.init(terminal: [
      "files-terminal": try JSONDecoder().decode(
        ServerSessionService.TerminalMetadata.self,
        from: JSONSerialization.data(withJSONObject: ["cwd": "/moved"])),
    ]))
    await owner.resumeRequests()
    try await waitForFiles {
      palette.flatRows.filter { $0.kind == .file }.map(\.title) == ["needle-after.txt"]
    }
    XCTAssertTrue(palette.isOpen)
    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .compactMap { $0.filePreviewContext?.location.path }, [])
  }

  static func workspaceRows(
    secondPane: Bool = false, reportedCWD: String = "/repo"
  ) throws -> SessionRowSnapshot {
    let tab: WorkspaceTabID = "files-tab"
    let pane: PaneContentID = "files-terminal"
    return try SessionRestoreFixture.rows(
      selectedTabID: tab,
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: pane)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: pane, tabID: tab,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/earlier-directory", reportedCWD: reportedCWD))
      ] + (secondPane ? [SessionRestoreFixture.panePayload(id: "other-terminal", tabID: tab)] : []),
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tab, paneIDs: secondPane ? [pane, "other-terminal"] : [pane],
          slotIDs: secondPane ? ["files-slot", "other-slot"] : ["files-slot"])
      ])
  }

  func makeRuntime(
    viewer: FilesOwnerFixture = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run")),
    owner: FilesOwnerFixture? = nil, methods: Set<String> = [],
    reconnect: (owner: FilesOwnerFixture, methods: Set<String>)? = nil,
    liveLayout: Bool = false,
    remoteAdapter: any TerminalRuntimeAdapter = RecordingClosePolicyTerminalRuntimeAdapter(),
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    confirmPaletteAction: @escaping @MainActor (ActionConfirmationPrompt) -> Bool = { _ in false },
    localControlEndpointFactory: LocalControlEndpointFactory? = nil,
    sshProfiles: SSHProfileRuntimeStore = SSHProfileRuntimeStore(loadProfiles: { [] }),
    usesSystemPasteboard: Bool = false,
    changeDomains requestedDomains: [String] = []
  ) async throws -> (IbudoRuntime, ForwardedWorkspaceGraph) {
    // A tools-capable owner advertises the tools domain, so the runtime waits for changes as a real one does.
    let changeDomains = requestedDomains.isEmpty && methods.contains("tools.read")
      ? ["tools"] : requestedDomains
    // Ghostty reads `.general` itself, so a test pasting through a real terminal needs it.
    let board = usesSystemPasteboard ? NSPasteboard.general : pasteboard
    let processState = FilesFixtureProcessState()
    let testName = name
    addTeardownBlock { @MainActor in processState.restore() }
    let snapshot = ServerSessionSnapshot(rows: try Self.workspaceRows())
    let owner = owner ?? FilesOwnerFixture(replies: [.layout("remote", snapshot)])
    let localClient = ServerServiceClient(transport: viewer)
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .server(ServerFilesService(client: localClient)),
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: runtimeTraceRecorder,
      pasteboard: board,
      confirmPaletteAction: confirmPaletteAction,
      sshProfileSearchRuntime: sshProfiles,
      sshService: ServerSSHService(client: localClient),
      postDispatchObserver: postDispatchObserver,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() },
      localControlEndpointFactory: localControlEndpointFactory)
    let runtime = RemoteServersRuntime(client: localClient, pasteboard: board) { _, epoch in
      let (owner, methods) = reconnect.flatMap {
        $0.owner.identity.epoch == epoch ? $0 : nil
      } ?? (owner, methods)
      var infoObject: [String: Any] = [
        "hostname": "owner", "home": "/remote-home", "os": "darwin",
        "methods": Array(
          ServerSessionService.methods.union([ServerSessionStream.method]).union(methods)),
        "hostDefaults": true, "sessionLayoutCleanup": true,
      ]
      if !changeDomains.isEmpty { infoObject["changeDomains"] = changeDomains }
      let info = try JSONDecoder().decode(
        ServerInfo.self,
        from: JSONSerialization.data(withJSONObject: infoObject))
      let handshake = ServerHandshake(
        info: info, cursor: ServerChangeCursor(identity: owner.identity, revision: 1))
      let loaded = try await ServerSessionService.loadForwarded(
        client: .init(transport: owner), handshake: handshake, expectedEpoch: epoch)
      return (handshake, loaded.service, loaded.layout)
    }
    local.remoteServers = runtime
    let viewStateRoot = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { @MainActor in
      processState.report(testName)
      if local.commandPaletteController.isOpen { local.commandPaletteController.close() }
      local.focusTransitionCoordinator.invalidatePendingFocus()
      await owner.resumeRequests()
      await runtime.finishWorkspaceSaving()
      if FileManager.default.fileExists(atPath: viewStateRoot.path) {
        try FileManager.default.removeItem(at: viewStateRoot)
      }
    }
    runtime.configureWorkspaceLoading(
      viewStateRoot: viewStateRoot, configuration: nil,
      trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in remoteAdapter })
    let listing = try makeListing(owner, id: UUID())
    runtime.apply(listing, identity: viewer.identity)
    try await waitForFiles { runtime.connectedGraph(for: owner.identity.serverID) != nil }
    let graph = try XCTUnwrap(runtime.connectedGraph(for: owner.identity.serverID))
    paneServer = graph.standInPaneCreateServer()
    let selection = runtime.dispatchSwitcherAction(
      .select(
        .init(
          serverID: graph.serverID, resourceID: graph.workspaceStore.selectedWorkspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = selection else { throw ServerServiceError.disconnected }
    graph.serveDiffOpens()
    // A late usage-score load legitimately refreshes and re-ranks Files, so settle it before counting searches.
    await local.waitForPendingCommandUsageLoad()
    return (local, graph)
  }

  func makeListing(
    _ owner: FilesOwnerFixture, id: UUID, socketPath: String = "/fixture/owner.sock"
  ) throws -> RemoteServersSnapshot {
    try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3],
        "servers": [
          [
            "id": id.uuidString, "profileID": UUID().uuidString,
            "displayName": "Owner", "installationID": owner.identity.serverID,
            "status": "connected",
            "endpoint": ["socketPath": socketPath, "epoch": owner.identity.epoch],
          ]
        ],
      ]))
  }

  func waitForFiles(
    file: StaticString = #filePath, line: UInt = #line, _ predicate: @escaping () -> Bool
  ) async throws {
    for _ in 0..<200 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected owner data to arrive", file: file, line: line)
  }
}

@MainActor
struct FilesFixtureProcessState {
  private let app = NSApplication.shared
  private let windows = NSApplication.shared.windows
  private let keyWindow = NSApplication.shared.keyWindow
  private let mainWindow = NSApplication.shared.mainWindow
  private let responders = NSApplication.shared.windows.map(\.firstResponder)
  private let coordinator = AppShellRouteContextProvider.focusTransitionCoordinator
  private let routeDiagnostics = AppShellRouteContextProvider.recordRouteContextDiagnostics
  private let paletteLifecycle = CommandPaletteFocusDiagnostics.recordLifecycle
  private let paletteResponder = CommandPaletteFocusDiagnostics.recordFirstResponderRequest

  private var createdWindows: [NSWindow] {
    app.windows.filter { window in !windows.contains { $0 === window } }
  }

  func report(_ testName: String) {
    let changedResponders = zip(windows, responders).filter { $0.firstResponder !== $1 }.count
    print(
      "Files fixture \(testName) created=\(createdWindows.count) "
        + "visible=\(createdWindows.filter(\.isVisible).count) keyChanged=\(app.keyWindow !== keyWindow) "
        + "mainChanged=\(app.mainWindow !== mainWindow) respondersChanged=\(changedResponders) "
        + "coordinatorReplaced=\(AppShellRouteContextProvider.focusTransitionCoordinator !== coordinator)"
    )
  }

  func restore() {
    for window in createdWindows { window.close() }
    for (window, responder) in zip(windows, responders) where window.firstResponder !== responder {
      window.makeFirstResponder(responder)
    }
    if app.mainWindow !== mainWindow {
      app.mainWindow?.resignMain()
      mainWindow?.makeMain()
    }
    if app.keyWindow !== keyWindow {
      app.keyWindow?.resignKey()
      keyWindow?.makeKey()
    }
    AppShellRouteContextProvider.focusTransitionCoordinator = coordinator
    AppShellRouteContextProvider.recordRouteContextDiagnostics = routeDiagnostics
    CommandPaletteFocusDiagnostics.recordLifecycle = paletteLifecycle
    CommandPaletteFocusDiagnostics.recordFirstResponderRequest = paletteResponder
  }
}
