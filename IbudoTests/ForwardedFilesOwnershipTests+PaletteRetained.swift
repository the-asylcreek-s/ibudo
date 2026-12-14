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
}
