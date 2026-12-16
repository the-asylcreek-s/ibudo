import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// A forwarded palette answers each keystroke from the files the owner's last search returned,
/// as the local palette does, instead of showing nothing until the next round trip.
extension ForwardedFilesOwnershipTests {
  func testViewerPaletteFilesAnswerTheNextKeystrokeBeforeTheOwnerReplies() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      files: ["/repo/NeedleFile.swift": "owner", "/repo/other.txt": "owner"])
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: Self.fileMethods)
    defer { viewer.remoteServers.activateLocal() }
    XCTAssertEqual(
      graph.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar")))
    try await waitForFiles { graph.files.tree.rootPath != nil }
    let palette = viewer.commandPaletteController
    palette.open(context: graph.actionContext(), scope: PaletteScopes.scope(id: "files"))

    palette.updateQuery("need")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])

    // Only the synchronous pass has run here; the owner has not answered the longer query.
    palette.updateQuery("needlefile")
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.map(\.title), ["NeedleFile.swift"])
  }

  func testForwardedPaletteScopesOwnerRowsButNotTheViewerWideSwitcherRows() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))],
      snippetTitle: "Owner snippet")
    let methods: Set<String> = [
      "changes.wait", "snippets.list", "snippets.read", "snippets.exchange.begin",
      "snippets.exchange.append", "snippets.exchange.submit", "snippets.exchange.status",
      "snippets.exchange.page", "snippets.exchange.release",
    ]
    let (viewer, graph) = try await makeRuntime(owner: owner, methods: methods)
    defer { viewer.remoteServers.activateLocal() }
    try await waitForFiles { viewer.snippets.map(\.title) == ["Owner snippet"] }
    let palette = viewer.commandPaletteController
    palette.open(context: graph.actionContext())

    palette.updateQuery("Owner snippet")
    await palette.waitForPendingSearchForTesting()
    let snippet = try XCTUnwrap(palette.flatRows.first { $0.kind == .snippet })
    XCTAssertTrue(RootSearchRow.isOwnerScopedUsageID(snippet.usageID))

    palette.updateQuery("Switch to")
    await palette.waitForPendingSearchForTesting()
    let switcher = try XCTUnwrap(palette.flatRows.first { $0.category == "Workspace" })
    XCTAssertFalse(RootSearchRow.isOwnerScopedUsageID(switcher.usageID))
    XCTAssertEqual(switcher.usageID, RootSearchRow.itemUsageID(switcher.id))
  }
}
