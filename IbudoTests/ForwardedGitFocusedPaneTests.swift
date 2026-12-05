import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class ForwardedGitFocusedPaneTests: ForwardedGitWorkspaceTestCase {
  func testForwardedGitPanelFollowsTheFocusedPane() async throws {
    let fixture = try await makeLocalGitFixture(ownerReportsDirectory: true)
    let tabID = WorkspaceTabID("tab-a")
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    func step(_ name: String, _ predicate: () -> Bool) async throws {
      do { try await waitUntil(predicate) } catch {
        let selected = graph.actionContext().selectedPane?.id
        XCTFail("\(name): selected=\(String(describing: selected)) state=\(String(describing: git.store.model(for: tabID)?.state))")
        throw error
      }
    }
    try await step("terminal") { git.store.model(for: tabID)?.state.resolvedContext?.repoRoot == "/repo" }
    let terminalContext = try XCTUnwrap(git.store.model(for: tabID)?.state.resolvedContext)
    let terminalID = terminalContext.sourcePaneContentID

    assertSuccess(fixture.runtime.actionDispatcher.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("owner.txt")]),
      context: graph.actionContext()))
    let diff = try XCTUnwrap(
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.first { $0.kind == .diff })
    _ = graph.claimFocus(diff.id, in: tabID)
    try await step("diff \(diff.id)") {
      git.store.model(for: tabID)?.state.resolvedContext?.sourcePaneContentID == diff.id
    }
    XCTAssertEqual(graph.actionContext().repo?.sourcePaneContentID, diff.id)
    // The same folder is the same Git target: no new request, nothing reset.
    XCTAssertEqual(git.store.model(for: tabID)?.state.resolvedContext?.requestID, terminalContext.requestID)

    var unfocused = graph.actionContext()
    unfocused.selectedPane = nil
    guard case .unavailable(let reason) = git.store.focusedSource(unfocused) else {
      return XCTFail("A pane without a folder must not borrow the last terminal")
    }
    XCTAssertEqual(reason, .noFolder)

    _ = graph.claimFocus(terminalID, in: tabID)
    try await step("back to terminal \(terminalID)") {
      git.store.model(for: tabID)?.state.resolvedContext?.sourcePaneContentID == terminalID
    }
    XCTAssertEqual(git.store.model(for: tabID)?.state.resolvedContext?.requestID, terminalContext.requestID)
    XCTAssertEqual(graph.actionContext().repo?.sourcePaneContentID, terminalID)
  }
}
