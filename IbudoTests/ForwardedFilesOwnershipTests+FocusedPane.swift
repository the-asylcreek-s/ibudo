import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

/// The forwarded Files panel shows the folder of the focused pane, like the local one.
extension ForwardedFilesOwnershipTests {
  private static func terminalAndBrowserRows() throws -> SessionRowSnapshot {
    let tab: WorkspaceTabID = "files-tab"
    return try SessionRestoreFixture.rows(
      selectedTabID: tab,
      tabs: [SessionRestoreFixture.tabPayload(id: tab, focusedPaneID: "files-terminal")],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "files-terminal", tabID: tab,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/earlier-directory", reportedCWD: "/repo")),
        SessionRestoreFixture.panePayload(
          id: "files-browser", tabID: tab, kind: .browser, terminalContext: nil,
          browserContext: BrowserPaneContext()),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tab, paneIDs: ["files-terminal", "files-browser"],
          slotIDs: ["files-slot", "browser-slot"])
      ])
  }

  private func openFocusedPaneFixture() async throws -> ForwardedWorkspaceGraph {
    let owner = FilesOwnerFixture(
      replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.terminalAndBrowserRows())),
        .mutation("preview-1"), .mutation("preview-2"),
      ],
      files: ["/repo/a.txt": "terminal folder", "/other/b.txt": "preview folder"])
    let (_, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      XCTFail("Could not open Files")
      return graph
    }
    return graph
  }

  func testForwardedFilesPanelFollowsTheFocusedPane() async throws {
    let graph = try await openFocusedPaneFixture()
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/repo" }

    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string("/other/b.txt"), "root_path": .string("/other"),
    ])) else { return XCTFail("Could not open the owner preview") }
    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/other" }
    let previewRoot = try XCTUnwrap(graph.files.tree.presentation().state.rootContext)
    XCTAssertFalse(previewRoot.isRemote)
    XCTAssertEqual(previewRoot.sourcePaneContentID, preview.id)

    _ = graph.claimFocus("files-browser", in: tabID)
    try await waitForFiles {
      graph.files.tree.presentation().state.directoryState == .unavailable(.noFolder)
    }
    XCTAssertNil(graph.files.tree.rootPath)

    _ = graph.claimFocus("files-terminal", in: tabID)
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/repo" }
  }

  func testNoSelectedPaneIsAnEmptyFolderNotAMissingTerminal() async throws {
    let graph = try await openFocusedPaneFixture()
    var context = graph.actionContext(focusedWindowID: "main-window")
    context.selectedPane = nil

    guard case .unavailable(let reason) = ForwardedFilesTree.resolveRoot(graph: graph, context: context)
    else { return XCTFail("Expected no root") }
    XCTAssertEqual(reason, .noFolder)
  }

  /// The reported bug: an SSH pane is the last terminal, then an owner-local preview is focused.
  func testOwnerLocalPreviewShowsItsRootWhenAnSSHPaneIsTheLastTerminal() async throws {
    let (owner, _, _) = try nestedToolOwner(extraMutations: 1)
    let (_, graph) = try await makeRuntime(
      owner: owner,
      methods: Self.fileMethods.union(CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods))
    guard case .succeeded = graph.dispatch(.init(id: "workspace_tab.toggle_files_sidebar")) else {
      return XCTFail("Could not open Files")
    }
    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string("/repo/other.txt"), "root_path": .string("/repo"),
    ])) else { return XCTFail("Could not open the owner preview") }
    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(graph.actionContext().lastTerminalLikePane?.id, "nested-pane")

    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/repo" }
    let root = try XCTUnwrap(graph.files.tree.presentation().state.rootContext)
    XCTAssertFalse(root.isRemote)
    XCTAssertEqual(root.sourcePaneContentID, preview.id)
  }

  func testForwardedSelectionSurvivesAPaneWithoutAFolder() async throws {
    let graph = try await openFocusedPaneFixture()
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    try await waitForFiles {
      guard case .loaded(let listing, _) = graph.files.tree.presentation().state.directoryState
      else { return false }
      return !listing.entries.isEmpty
    }
    guard case .loaded(let listing, _) = graph.files.tree.presentation().state.directoryState,
      let entry = listing.entries.first
    else { return XCTFail("Expected the terminal folder listing") }
    graph.files.tree.select(entry.id)

    _ = graph.claimFocus("files-browser", in: tabID)
    try await waitForFiles {
      graph.files.tree.presentation().state.directoryState == .unavailable(.noFolder)
    }
    _ = graph.claimFocus("files-terminal", in: tabID)
    try await waitForFiles { graph.files.tree.presentation().state.rootContext?.rootPath == "/repo" }

    XCTAssertEqual(graph.files.tree.presentation().state.selectedEntryID, entry.id)
  }

  func testOpeningARootlessFileFromAPaneWithoutAFolderRootsAtTheLastTerminal() async throws {
    let graph = try await openFocusedPaneFixture()
    let tabID = graph.workspaceStore.selectedTabStore.selectedTabID
    _ = graph.claimFocus("files-browser", in: tabID)

    guard case .succeeded = graph.dispatch(.init(id: "file_preview.open", payload: [
      "path": .string("/repo/a.txt")
    ])) else { return XCTFail("Could not open the owner preview") }

    let preview = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .filePreview })
    XCTAssertEqual(preview.filePreviewContext?.location.local?.rootPath, "/repo")
  }
}
