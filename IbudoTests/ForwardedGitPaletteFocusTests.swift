import AppKit
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

/// ⌘K branch modals in a forwarded workspace must claim the palette's parked focus like local ones.
@MainActor
final class ForwardedGitPaletteFocusTests: ForwardedGitWorkspaceTestCase {
  /// Stands in for the real sheet: records the presented panel and runs the coordinator's
  /// completion when the coordinator ends it.
  private final class FakeSheet {
    var panel: NSPanel?
    var complete: (@MainActor () -> Void)?

    func cancel() {
      func cancelButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == "Cancel" { return button }
        return view.subviews.lazy.compactMap { cancelButton(in: $0) }.first
      }
      cancelButton(in: panel?.contentView)?.performClick(nil)
    }
  }

  private struct Harness {
    let fixture: LocalGitFixture
    let graph: ForwardedWorkspaceGraph
    let palette: CommandPaletteController
    let sheet: FakeSheet
    var focus: FocusTransitionCoordinator { fixture.runtime.focusTransitionCoordinator }
  }

  func testForwardedRenameModalClaimsPaletteFocusAndRestoresItOnCancel() async throws {
    let harness = try await makeHarness()
    try await runBranchAction(
      harness, query: "main", action: GitBranchActionID.openRenameCurrentBranchModal.rawValue)
    try await assertModalClaimsAndRestoresFocus(harness)
  }

  func testForwardedCheckoutRemoteModalClaimsPaletteFocusAndRestoresItOnCancel() async throws {
    let harness = try await makeHarness()
    try await runBranchAction(
      harness, query: "origin/topic", action: GitBranchActionID.openCheckoutRemoteBranchModal.rawValue)
    try await assertModalClaimsAndRestoresFocus(harness)
  }

  // MARK: - Helpers

  private func makeHarness() async throws -> Harness {
    let sheet = FakeSheet()
    let parent = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
      styleMask: [.titled], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    parent.orderFront(nil)
    GitBranchInputModalCoordinator.beginSheetForTesting = { _, panel, complete in
      sheet.panel = panel
      sheet.complete = complete
    }
    GitBranchInputModalCoordinator.endSheetForTesting = { _, _ in sheet.complete?() }
    let fixture = try await makeLocalGitFixture()
    await fixture.remote.publishTrackingBranch()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    try await waitUntil {
      git.store.model(for: "tab-a")?.repositoryModel?.currentSnapshot.branches
        .contains { $0.fullRefName == "refs/remotes/origin/topic" } == true
    }
    let palette = fixture.runtime.commandPaletteController
    addTeardownBlock { @MainActor in
      if palette.isOpen { palette.close() }
      GitBranchInputModalCoordinator.beginSheetForTesting = nil
      GitBranchInputModalCoordinator.endSheetForTesting = nil
      parent.close()
    }
    return Harness(fixture: fixture, graph: graph, palette: palette, sheet: sheet)
  }

  /// Opens the palette, finds the branch row and runs one of its ⌘K actions.
  private func runBranchAction(
    _ harness: Harness, query: String, action: String
  ) async throws {
    let palette = harness.palette
    palette.open(context: harness.graph.actionContext())
    palette.updateQuery(query)
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.kind, .gitBranch)
    palette.openActionList()
    let index = try XCTUnwrap(palette.actionListActions.firstIndex { $0.actionID?.rawValue == action })
    palette.selectActionListRow(index)
    palette.runActionListSelected()
    XCTAssertFalse(palette.isOpen)
    try await waitUntil { harness.sheet.panel != nil }
  }

  private func assertModalClaimsAndRestoresFocus(_ harness: Harness) async throws {
    XCTAssertNil(harness.palette.claimTransferredFocus(), "the modal should already have claimed it")
    XCTAssertEqual(harness.focus.activeRestorationCountForTesting, 1)

    harness.sheet.cancel()
    XCTAssertEqual(harness.focus.activeRestorationCountForTesting, 0)
  }
}
