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

  func testRemoteFilesIgnoreTheViewerDecoy() async throws {
    let rows = try Self.workspaceRows()
    let root = "/Users/asyl/ibd5-fixture/repo"
    let path = root + "/README.md"
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: rows), resetCounter: 0),
        .mutation("new-tab"), .mutation("preview"), .mutation("directory"),
      ],
      files: [path: "owner contents"])
    let viewer = FilesOwnerFixture(
      replies: [], identity: .init(serverID: "viewer", epoch: "viewer-run"),
      files: [path: "viewer"])
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let (local, remote) = try await makeRuntime(
      viewer: viewer, owner: owner, methods: Self.fileMethods, liveLayout: true, remoteAdapter: adapter)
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
    adapter.emitMetadata(paneID, .workingDirectory("file://owner\(root)"))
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
    }
    XCTAssertEqual(remote.actionContext().selectedPane?.kind, paneKind)
    let row = try await openOwnerFilePalette(local)
    XCTAssertEqual(row.primaryAction.payload?["path"], .string(path))
    XCTAssertEqual(
      Set(row.secondaryActions.compactMap(\.actionID)),
      ["file_tree.copy_path", "file_tree.copy_relative_path"])
    let palette = local.commandPaletteController
    if paneKind == .filePreview {
      palette.runSelected()
    } else {
      palette.openActionList()
      XCTAssertTrue(palette.isActionListOpen)
      palette.updateActionListQuery("Open Preview")
      palette.runActionListSelected()
    }
    guard palette.feedback == nil else { return XCTFail(palette.feedback ?? "") }
    XCTAssertFalse(palette.isOpen)
    await local.waitForPendingCommandUsageWrites()
    XCTAssertNil(try local.commandUsageStore.usageEntry(actionID: row.usageID))
    let tab = try XCTUnwrap(remote.workspaceStore.selectedTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.paneContents.first { $0.filePreviewContext?.location.path == path })
    XCTAssertEqual(tab.focusState.selectedPaneContentID, pane.id)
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
      ActionRequest(id: "command_palette.open"),
      context: local.activeActionContext(focusedWindowID: "main-window"))
    XCTAssertEqual(open, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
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

  func testOlderRemoteServerRefusesUploadWithoutOpeningViewerPicker() async throws {
    _ = NSApplication.shared
    let (viewer, graph) = try await makeRuntime()
    let context = graph.actionContext()
    let request = ActionRequest(id: "ssh.upload_files")
    // The fixture server predates files.upload.*, so the forwarded picker asks for an update.
    let updateRequired = ActionUnavailable(
      reason: "Update Ibudo on the remote server.", diagnosticCode: "remote_workspace_update_required")
    var messages: [String] = []
    func dispatch(_ request: ActionRequest) -> ActionDispatchResult {
      CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
        request, context: context, runtime: viewer.commandRoutingRuntime, source: "menu",
        showRemoteRefusal: { messages.append($0) })
    }
    XCTAssertEqual(
      viewer.actionDispatcher.availability(request, context: context),
      .unavailable(updateRequired))
    XCTAssertTrue(messages.isEmpty)
    XCTAssertEqual(dispatch(request), .unavailable(updateRequired))
    XCTAssertEqual(messages, ["Update Ibudo on the remote server."])
    XCTAssertFalse(viewer.openUploadPicker(context: context))
    XCTAssertNil(viewer.uploadPickerCoordinator)

    graph.suspend()
    let createTab = ActionRequest(id: "workspace_tab.create")
    let localTabCount = viewer.selectedWorkspaceTabStore.tabs.count
    let remoteTabCount = graph.workspaceStore.selectedTabStore.tabs.count
    XCTAssertEqual(
      viewer.actionDispatcher.availability(createTab, context: context),
      .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(messages.count, 1)
    XCTAssertEqual(dispatch(createTab), .unavailable(ForwardedWorkspaceGraph.offlineAction))
    XCTAssertEqual(messages, [
      "Update Ibudo on the remote server.",
      "Remote server offline. Reconnect to change its layout.",
    ])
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
    let pane = try XCTUnwrap(
      remote.workspaceStore.selectedTabStore.selectedTab?.paneContents
        .first { $0.kind == .filePreview })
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
    palette.open(context: graph.actionContext())
    palette.updateQuery("matching")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(
      palette.flatRows.filter { $0.kind == .file }.map(\.title), ["matching-first.txt"])

    await owner.addFile("/repo/matching-second.txt")
    palette.updateQuery("matching-second")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })

    palette.close()
    palette.open(context: graph.actionContext())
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
    palette.open(context: graph.actionContext())
    palette.updateQuery("retry-owner")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains { $0.kind == .file })

    palette.close()
    palette.open(context: graph.actionContext())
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
    palette.open(context: graph.actionContext())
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
    palette.open(context: graph.actionContext())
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
    confirmPaletteAction: @escaping @MainActor (ActionConfirmationPrompt) -> Bool = { _ in false }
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
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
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
    let selection = runtime.dispatchSwitcherAction(
      .select(
        .init(
          serverID: graph.serverID, resourceID: graph.workspaceStore.selectedWorkspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = selection else { throw ServerServiceError.disconnected }
    return (local, graph)
  }

  func makeListing(_ owner: FilesOwnerFixture, id: UUID) throws -> RemoteServersSnapshot {
    try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3],
        "servers": [
          [
            "id": id.uuidString, "profileID": UUID().uuidString,
            "displayName": "Owner", "installationID": owner.identity.serverID,
            "status": "connected",
            "endpoint": ["socketPath": "/fixture/owner.sock", "epoch": owner.identity.epoch],
          ]
        ],
      ]))
  }

  func waitForFiles(_ predicate: @escaping () -> Bool) async throws {
    for _ in 0..<200 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected owner data to arrive")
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

actor FilesOwnerFixture: ServerServiceTransport {
  let identity: ServerIdentity
  let session: SessionPersistenceTransport
  private var files: [String: String]
  private var paused: Set<String>
  private var pending: [CheckedContinuation<Void, Never>] = []
  private(set) var requests: [String] = []
  var fileRequests: [String] { requests.filter { $0.hasPrefix("files.") } }
  var snippetRequests: [String] { requests.filter { $0.hasPrefix("snippets.") } }
  private var watchRevision: UInt64 = 0
  private var searchPage: [[String: Any]] = []
  private var watchCancelled = false
  private var failFirstSearch: Bool

  init(
    replies: [SessionPersistenceTransport.Reply],
    identity: ServerIdentity = ServerIdentity(serverID: "owner", epoch: "epoch"),
    files: [String: String] = [:], paused: Set<String> = [], failFirstSearch: Bool = false,
    snippetTitle: String? = nil
  ) {
    self.identity = identity
    self.session = SessionPersistenceTransport(
      replies: replies, identity: identity, snippetTitle: snippetTitle)
    self.files = files
    self.paused = paused
    self.failFirstSearch = failFirstSearch
  }

  func notifyFileChange() { watchRevision += 1 }

  func addFile(_ path: String) { files[path] = "owner" }

  func waitForRequests(_ methods: Set<String>) async throws -> Bool {
    for _ in 0..<200 {
      if methods.isSubset(of: fileRequests) { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func waitForWatchCancellation() async throws -> Bool {
    for _ in 0..<200 {
      if watchCancelled { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  func resumeRequests() {
    paused.removeAll()
    let requests = pending
    pending.removeAll()
    for request in requests { request.resume() }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    requests.append(method)
    guard method.hasPrefix("files.") else {
      return try await session.exchange(request, timeout: timeout)
    }
    let owner = try XCTUnwrap(call["identity"] as? [String: String])
    XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    if paused.contains(method) { await withCheckedContinuation { pending.append($0) } }
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    let root = try XCTUnwrap(payload["root"] as? String)
    let result: Any
    switch method {
    case "files.list":
      let path = try XCTUnwrap(payload["path"] as? String)
      let entries: [[String: Any]] = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard (file as NSString).deletingLastPathComponent == path else { return nil }
        return [
          "name": (file as NSString).lastPathComponent, "kind": "file", "size": body.utf8.count,
        ]
      }
      result = ["entries": entries, "limited": false, "token": "", "pages": 0]
    case "files.search":
      if failFirstSearch {
        failFirstSearch = false
        throw ServerServiceError.disconnected
      }
      // Like the server, a scan keeps what it found; later changes need another scan.
      searchPage = files.sorted { $0.key < $1.key }.compactMap { file, body in
        guard file.hasPrefix(root + "/") else { return nil }
        return ["path": file, "kind": "file", "size": body.utf8.count]
      }
      result = [
        "token": "search", "pages": 1,
        "summary": [
          "skipped": 0, "limited": 0, "depth": 1, "elapsed": 1, "reasons": [],
        ],
      ]
    case "files.page":
      result = searchPage
    case "files.watch":
      do {
        guard watchRevision > 0 else {
          try await Task.sleep(for: .seconds(30))
          throw ServerServiceError.disconnected
        }
        let after = try XCTUnwrap(payload["after"] as? UInt64)
        while after == watchRevision { try await Task.sleep(for: .milliseconds(10)) }
        result = ["after": watchRevision, "changed": after != 0]
      } catch {
        watchCancelled = Task.isCancelled
        throw error
      }
    case "files.stat", "files.read":
      let path = try XCTUnwrap(payload["path"] as? String)
      let data = Data(try XCTUnwrap(files[path]).utf8)
      if method == "files.read" {
        result = [
          "kind": "file", "size": data.count, "offset": 0, "data": data.base64EncodedString(),
          "revision": "fixture", "hasMore": false,
        ]
      } else {
        result = ["kind": "file", "size": data.count]
      }
    default: throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "result": result, "identity": owner,
      ],
    ])
  }
}
