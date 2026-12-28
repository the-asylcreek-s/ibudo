import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

/// ⌘K options on Git branch rows in a forwarded workspace come from the owner's repository and run through the owner.
@MainActor
final class ForwardedPaletteOptionsTests: ForwardedGitWorkspaceTestCase {
  func testRenameWorkspaceIsAboutTheRemoteWorkspaceBeingShown() async throws {
    let fixture = try await makeLocalGitFixture()
    let graph = try fixture.activateRemote()
    let runtime = fixture.runtime
    let rename = ActionRequest(id: "workspace.open_rename_modal")
    XCTAssertNotEqual(
      runtime.actionDispatcher.availability(rename, context: graph.actionContext()), .available,
      "The remote default workspace cannot be renamed")

    _ = graph.workspaceStore.createWorkspace(name: "Remote work")
    let shown = try XCTUnwrap(graph.workspaceStore.workspaces.last?.id)
    _ = graph.workspaceStore.selectWorkspace(shown)

    assertSuccess(runtime.actionDispatcher.dispatch(rename, context: graph.actionContext()))
    XCTAssertEqual(
      runtime.workspaceRenameIntent.requested,
      ServerResourceReference(serverID: graph.serverID, resourceID: shown.rawValue))
  }

  func testForwardedRowsOfferTheOwnersGitCommandKOptions() async throws {
    let fixture = try await makeLocalGitFixture()
    await fixture.remote.publishTrackingBranch()
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(.init(id: "workspace_tab.toggle_git_sidebar")))
    let git = try XCTUnwrap(graph.git)
    try await waitUntil {
      git.store.model(for: "tab-a")?.repositoryModel?.currentSnapshot.branches.contains {
        $0.kind == .remoteTracking
      } == true
    }
    let viewer = fixture.runtime
    let palette = viewer.commandPaletteController
    defer { if palette.isOpen { palette.close() } }

    // Branches scope: the owner's remote-tracking branch can be deleted on its remote.
    assertSuccess(
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "palette.scope.branches"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")))
    try await waitUntil { palette.flatRows.contains { $0.title == "origin/topic" } }
    let remote = try XCTUnwrap(palette.flatRows.first { $0.title == "origin/topic" })
    // The current branch already tracks it, so there is no "Set as Upstream" entry.
    XCTAssertEqual(remote.secondaryActions.map(\.title), ["Checkout Branch As", "Delete on Remote"])
    let delete = try XCTUnwrap(remote.secondaryActions.last)
    XCTAssertEqual(delete.actionID, "git.delete_remote_branch")
    XCTAssertEqual(delete.payload?["repository_id"], .string("/repo"))
    XCTAssertEqual(delete.payload?["full_ref_name"], .string("refs/remotes/origin/topic"))
    XCTAssertTrue(delete.enabled, delete.unavailableReason ?? "")
    let local = try XCTUnwrap(palette.flatRows.first { $0.id == "git-branch:refs/heads/\(try currentBranch(graph))" })
    XCTAssertTrue(local.secondaryActions.contains { $0.actionID == "git.unset_upstream" })
    palette.close()

    // Root rows: the owner's Fetch and Pull carry their variants on ⌘K.
    assertSuccess(
      viewer.actionDispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: viewer.activeActionContext(focusedWindowID: "main-window")))
    try await waitUntil { palette.flatRows.contains { $0.id == "action:git.pull" } }
    let fetch = try XCTUnwrap(palette.flatRows.first { $0.id == "action:git.fetch" })
    XCTAssertTrue(fetch.secondaryActions.contains { $0.actionID == "git.fetch_prune" && $0.enabled })
    let pull = try XCTUnwrap(palette.flatRows.first { $0.id == "action:git.pull" })
    // The branch is up to date, so there is nothing to fast-forward.
    XCTAssertEqual(
      Set(pull.secondaryActions.compactMap(\.actionID)), ["git.pull_merge", "git.pull_rebase"])
  }

  private func currentBranch(_ graph: ForwardedWorkspaceGraph) throws -> String {
    try XCTUnwrap(graph.actionContext().repo?.branch)
  }
}
