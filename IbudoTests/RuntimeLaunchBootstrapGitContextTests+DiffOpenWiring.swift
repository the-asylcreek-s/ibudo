import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// The owner's Diff opens go through the real opener and a stand-in server, with no override seam:
/// one `diff.open`, and the pane the server's row brings is selected by the app.
@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  @MainActor
  private struct DiffOwner {
    let runtime: IbudoRuntime
    let server: PaneCreateServer
    let repo: URL

    var diffPanes: [PaneContentRecord] {
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .diff } ?? []
    }

    /// The Diff pane is in the store and is the tab's selected pane.
    var diffIsSelected: Bool {
      guard let diff = diffPanes.first else { return false }
      return runtime.currentActionContext().selectedPane?.id == diff.id
    }
  }

  private func makeDiffOwner() async throws -> DiffOwner {
    let repo = try makeGitRepository()
    addTeardownBlock { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: repo.path)
    runtime.diffPaneOpenerOverride = nil
    let server = runtime.paneCreateServer
    await runtime.reconcileGitFocusedRepoRuntime()
    return DiffOwner(runtime: runtime, server: server, repo: repo)
  }

  private func paletteRow(
    _ query: String, is actionID: ActionID, in owner: DiffOwner
  ) async throws -> CommandPaletteController {
    let palette = owner.runtime.commandPaletteController
    palette.open(context: owner.runtime.currentActionContext(focusedWindowID: nil))
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, actionID)
    return palette
  }

  func testOwnerGitRowOpenSendsOneDiffOpenAndSelectsTheArrivedPane() async throws {
    let owner = try await makeDiffOwner()
    let source = try XCTUnwrap(owner.runtime.currentActionContext().selectedPane?.id)

    // The Git panel row's own path, which awaits the open.
    let sent = dispatchGitPanelActionIfAsync(
      ActionRequest(id: "git.open_diff_pane"), context: owner.runtime.currentActionContext(),
      runtime: owner.runtime,
      tracing: ActionDispatchTraceContext(runtimeTraceRecorder: owner.runtime.runtimeTraceRecorder))
    guard case .succeeded = sent else {
      return XCTFail("Expected the row to take the async path, got \(String(describing: sent))")
    }
    try await waitForPaneArrival { owner.diffIsSelected }

    XCTAssertEqual(owner.server.diffReceived.count, 1)
    let command = try XCTUnwrap(owner.server.diffReceived.first)
    XCTAssertEqual(command.tabID, owner.runtime.workspaceTabStore.selectedTabID.rawValue)
    XCTAssertEqual(command.sourcePaneID, source.rawValue)
    XCTAssertEqual(command.context.repoRoot, canonicalPath(owner.repo))
    XCTAssertEqual(command.context.capturedSource, .uncommitted)
    XCTAssertNil(command.context.selectedFile)
    XCTAssertEqual(owner.diffPanes.count, 1)
  }

  /// The palette restores the keyboard when the dispatch finishes, so the pane must be there by then.
  func testOwnerPaletteOpenDiffPaneFinishesOnlyOncePaneIsInTheStoreAndSelected() async throws {
    let owner = try await makeDiffOwner()
    let palette = try await paletteRow(
      "Open Diff Pane in Current Slot", is: "git.open_diff_pane", in: owner)
    owner.server.holdsReplies = true

    palette.runSelected()
    try await waitForPaneArrival { owner.server.diffReceived.count == 1 }
    XCTAssertTrue(owner.diffPanes.isEmpty)
    owner.server.releaseReplies()
    await palette.waitForPendingDispatchForTesting()

    XCTAssertTrue(owner.diffIsSelected)
    XCTAssertEqual(owner.server.diffReceived.count, 1)
  }

  func testOwnerPaletteDiffCommentFinishesOnlyOncePaneIsInTheStoreAndSelected() async throws {
    let owner = try await makeDiffOwner()
    let comment = try gitDiffComment(context: resolvedContext(in: owner.runtime))
    let store = owner.runtime.selectedWorkspaceTabStore
    _ = store.addComposerSourceComment(comment, for: store.selectedTabID)
    let palette = try await paletteRow("Review", is: "composer.comment.open", in: owner)
    owner.server.holdsReplies = true

    palette.runSelected()
    try await waitForPaneArrival { owner.server.diffReceived.count == 1 }
    XCTAssertTrue(owner.diffPanes.isEmpty)
    owner.server.releaseReplies()
    await palette.waitForPendingDispatchForTesting()

    XCTAssertTrue(owner.diffIsSelected)
    XCTAssertEqual(owner.server.diffReceived.count, 1)
    XCTAssertEqual(owner.server.diffReceived.first?.context.selectedFile, "a.txt")
  }

  func testOwnerRefusedDiffCommentOpenIsReportedWithTheServersCode() async throws {
    let owner = try await makeDiffOwner()
    let comment = try gitDiffComment(context: resolvedContext(in: owner.runtime))
    let store = owner.runtime.selectedWorkspaceTabStore
    _ = store.addComposerSourceComment(comment, for: store.selectedTabID)
    owner.server.refusal = "invalid_diff"

    let result = await openWorkspaceTabComposerSourceCommentAsync(
      tabID: store.selectedTabID, commentID: comment.id, runtime: owner.runtime, projection: nil)

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected unavailable, got \(result)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "invalid_diff")
    XCTAssertTrue(owner.diffPanes.isEmpty)
  }
}
