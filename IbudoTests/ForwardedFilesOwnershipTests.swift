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
  /// Answers the `pane.create` of the graph `makeRuntime` made last.
  var paneServer: PaneCreateServer?
  static var fileMethods: Set<String> {
    ["files.list", "files.page", "files.search", "files.watch", "files.stat", "files.read"]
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

  func testOwnerPreviewWatchReloadsFileAndStopsWhenFocusMoves() async throws {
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
      previewRequestID: graph.files.previews.model(for: pane.id)?.currentRequestID,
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
      previewRequestID: graph.files.previews.model(for: revealed.id)?.currentRequestID,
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
      previewRequestID: graph.files.previews.model(for: revealed.id)?.currentRequestID, commentID: comment.id))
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
        .layout("remote", ServerSessionSnapshot(rows: rows), resetCounter: 0),
        .mutation("new-tab"),
      ],
      files: [path: "owner contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"),
      files: [path: "viewer"])
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods, liveLayout: true)
    XCTAssertTrue(remote.sessionPersistenceCoordinator.replaysLayoutAction("workspace_tab.create"))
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
    XCTAssertNotEqual(local.paletteWorkspaceIdentity, filesOrigin)
    _ = try XCTUnwrap(remote.selectedSurface())
    let paneID = try XCTUnwrap(remote.actionContext().selectedPane?.id)
    try await waitForFiles { remote.sessionWriter.revision == "new-tab" }
    let submissions = await owner.session.submissions
    let committed = try XCTUnwrap(submissions.last { $0.method == "replace" }?.snapshot)
    await owner.session.publishLayout(.layout(
      "new-tab", committed, resetCounter: 0, terminalMetadata: [paneID.rawValue: ["cwd": root]]))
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
    await local.waitForPendingCommandUsageWrites()
    XCTAssertNil(try local.commandUsageStore.usageEntry(actionID: row.usageID))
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
    let clipboard = AppKitTerminalPasteboard()
    let original = try XCTUnwrap(clipboard.snapshot())
    defer { XCTAssertTrue(clipboard.restore(original)) }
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
      XCTAssertEqual(NSPasteboard.general.string(forType: .string), path)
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
    let ownerScans = await owner.fileRequests.filter { $0 == "files.search" }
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

  func testReopeningPaletteWithFilesClosedRescansTheOwner() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/matching-first.txt": "owner"])
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    let palette = local.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("matching")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(
      palette.flatRows.filter { $0.kind == .file }.map(\.title), ["matching-first.txt"])

    await owner.addFile("/repo/matching-second.txt")
    palette.updateQuery("matching-second")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })

    palette.close()
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))
    palette.updateQuery("matching-second")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(
      palette.flatRows.filter { $0.kind == .file }.map(\.title), ["matching-second.txt"])
    let requests = await owner.fileRequests
    XCTAssertEqual(requests.filter { $0 == "files.search" }.count, 2)
    XCTAssertFalse(requests.contains("files.watch"))
  }

  func testWatchChangesAllowForwardedSearchToPublishBeforeOneFollowUp() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/matching-first.txt": "owner"], paused: ["files.page"])
    await owner.notifyFileChange()
    let (local, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    defer { local.remoteServers.activateLocal() }
    let shown = graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar"))
    guard case .succeeded = shown else { return XCTFail("Files refused: \(shown)") }

    func listCount() async -> Int { await owner.fileRequests.filter { $0 == "files.list" }.count }
    func searchCount() async -> Int { await owner.fileRequests.filter { $0 == "files.search" }.count }
    let baseline = try await owner.waitForRequests(["files.watch"])
    XCTAssertTrue(baseline)
    for _ in 0..<200 {
      if await listCount() >= 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let baselineListings = await listCount()
    XCTAssertEqual(baselineListings, 2)

    let identity = try XCTUnwrap(local.fileTreePanelPresentation().searchSnapshot?.identity)
    local.updateFileTreePanelSearchQuery(FileSearchQuery(rawText: "matching"), expectedIdentity: identity)
    let paging = try await owner.waitForRequests(["files.page"])
    XCTAssertTrue(paging)
    // Added after the first scan was taken: only the follow-up scan can find it.
    await owner.addFile("/repo/matching-second.txt")
    for count in 3...5 {
      await owner.notifyFileChange()
      for _ in 0..<200 {
        if await listCount() >= count { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      let listings = await listCount()
      XCTAssertEqual(listings, count)
    }
    let scansWhilePaging = await searchCount()
    XCTAssertEqual(scansWhilePaging, 1)

    await owner.resumeRequests()
    try await waitForFiles { local.fileTreePanelPresentation().searchSnapshot?.results.count == 1 }
    let scansAtPublication = await searchCount()
    XCTAssertEqual(scansAtPublication, 1)
    try await waitForFiles { local.fileTreePanelPresentation().searchSnapshot?.results.count == 2 }
    let finalScans = await searchCount()
    XCTAssertEqual(finalScans, 2)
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
    XCTAssertEqual(requests.filter { $0 == "files.search" }.count, 2)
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

    adapter.emitMetadata("files-terminal", .workingDirectory("file://owner/moved"))
    try await waitForFiles {
      FileTreePanelModel(presentation: local.fileTreePanelPresentation()).visibleRows
        .map(\.entry.absolutePath) == ["/moved/needle-after.txt"]
        && palette.flatRows.filter { $0.kind == .file }.map(\.title) == ["needle-after.txt"]
    }
  }

  func testQueuedPaletteEnterDoesNotOpenAFileFromTheNextDirectory() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows())), .mutation("directory")],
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

    adapter.emitMetadata("files-terminal", .workingDirectory("file://owner/moved"))
    await owner.resumeRequests()
    try await waitForFiles {
      palette.flatRows.filter { $0.kind == .file }.map(\.title) == ["needle-after.txt"]
    }
    XCTAssertTrue(palette.isOpen)
    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .compactMap { $0.filePreviewContext?.location.path }, [])
  }

  func testPaletteConfirmationCannotSurviveLeavingAndReturningToTheOwner() async throws {
    try await checkPaletteCloseConfirmation(switchWithinGraph: false)
  }

  func testPaletteConfirmationCannotCloseAPaneAfterSelectingAnotherWorkspaceOnSameOwner()
    async throws
  {
    try await checkPaletteCloseConfirmation(switchWithinGraph: true)
  }

  private func checkPaletteCloseConfirmation(switchWithinGraph: Bool) async throws {
    let rows = try Self.workspaceRows(secondPane: true)
    let replies: [SessionPersistenceTransport.Reply] =
      [.layout("remote", ServerSessionSnapshot(rows: rows))]
      + (switchWithinGraph ? [.mutation("created")] : []) + [.mutation("closed")]
    let owner = FilesOwnerFixture(replies: replies)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let prompt = ActionConfirmationPrompt(
      title: "Close terminal?", message: "A job is running.", destructive: true)
    adapter.closeResults["files-terminal"] = .requiresConfirmation(prompt)
    var onConfirm: (() -> Void)?
    var shown = false
    var closeDispatches = 0
    let (local, graph) = try await makeRuntime(
      owner: owner, remoteAdapter: adapter,
      postDispatchObserver: { request, _ in
        if request.id == "pane.close" { closeDispatches += 1 }
      }
    ) { received in
      XCTAssertEqual(received.id, prompt.id)
      shown = true
      onConfirm?()
      return true
    }
    let workspaceA = graph.workspaceStore.selectedWorkspaceID
    let workspaceB: WorkspaceID?
    let panesInB: [PaneContentRecord]?
    if switchWithinGraph {
      guard case .succeeded = graph.dispatch(ActionRequest(id: "workspace.create")) else {
        return XCTFail("Workspace B could not be created")
      }
      workspaceB = graph.workspaceStore.selectedWorkspaceID
      XCTAssertNotEqual(workspaceB, workspaceA)
      panesInB = graph.workspaceStore.selectedTabStore.selectedTab?.paneContents
      let selected = local.remoteServers.dispatchSwitcherAction(
        .select(.init(serverID: graph.serverID, resourceID: workspaceA.rawValue)),
        confirmation: .none)
      XCTAssertEqual(selected, .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    } else {
      workspaceB = nil
      panesInB = nil
    }
    let storeA = graph.workspaceStore.selectedTabStore
    onConfirm = { [weak local, weak graph] in
      guard let local, let graph else { return XCTFail("Missing workspace") }
      if !switchWithinGraph { local.remoteServers.activateLocal() }
      let result = local.remoteServers.dispatchSwitcherAction(
        .select(.init(serverID: graph.serverID, resourceID: (workspaceB ?? workspaceA).rawValue)),
        confirmation: .none)
      XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    }
    let palette = local.commandPaletteController
    _ = try XCTUnwrap(graph.selectedSurface())
    graph.focusSelectedPane()
    palette.open(context: graph.actionContext())
    palette.updateQuery("Close Pane")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.actionID, "pane.close")
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertTrue(shown)
    XCTAssertEqual(closeDispatches, 1, "Only the unconfirmed request may reach dispatch")
    XCTAssertFalse(
      adapter.closeRequests.contains { _, reason in
        if case .userConfirmed = reason { return true }
        return false
      })
    XCTAssertEqual(storeA.selectedTab?.paneContents.count, 2)
    if let workspaceB {
      XCTAssertTrue(local.remoteServers.activeGraph === graph)
      XCTAssertEqual(graph.workspaceStore.selectedWorkspaceID, workspaceB)
      XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTab?.paneContents, panesInB)
    }
  }

  static func workspaceRows(secondPane: Bool = false) throws -> SessionRowSnapshot {
    let tab: WorkspaceTabID = "files-tab"
    let pane: PaneContentID = "files-terminal"
    return try SessionRestoreFixture.rows(
      selectedTabID: tab,
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: pane)],
      panes: [
        SessionRestoreFixture.panePayload(
          id: pane, tabID: tab,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/earlier-directory", reportedCWD: "/repo"))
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
    localControlEndpointFactory: LocalControlEndpointFactory? = nil
  ) async throws -> (IbudoRuntime, ForwardedWorkspaceGraph) {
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
      confirmPaletteAction: confirmPaletteAction,
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: localClient),
      postDispatchObserver: postDispatchObserver,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() },
      localControlEndpointFactory: localControlEndpointFactory)
    let runtime = RemoteServersRuntime(client: localClient) { _, epoch in
      let (owner, methods) = reconnect.flatMap {
        $0.owner.identity.epoch == epoch ? $0 : nil
      } ?? (owner, methods)
      let info = try JSONDecoder().decode(
        ServerInfo.self,
        from: JSONSerialization.data(withJSONObject: [
          "hostname": "owner", "home": "/remote-home", "os": "darwin",
          "methods": Array(ServerSessionService.methods.union(methods)), "hostDefaults": true,
          "sessionLayoutCleanup": liveLayout,
        ]))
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
