import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

@MainActor
extension ForwardedFilesOwnershipTests {
  func testReloadConfigRunsOnThisMacAndCopyActionContextRunsInTheForwardedWorkspace() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))])
    let (local, graph) = try await makeRuntime(owner: owner)
    let context = graph.actionContext()

    // The graph is the active target: a workspace action is routed to it, an app-wide one is not.
    XCTAssertNotNil(
      local.remoteServers.actionRoute(ActionRequest(id: "terminal.new_pane"), context: context))
    XCTAssertTrue(RemoteServersRuntime.appWideActionIDs.contains("terminal.reload_config"))
    XCTAssertNil(
      local.remoteServers.actionRoute(ActionRequest(id: "terminal.reload_config"), context: context))
    // It reaches this Mac's handler rather than being refused for the forwarded workspace. The
    // test adapters cannot reload, so the handler reports them as failed.
    let reload = try await local.actionDispatcher.dispatchAsync(
      ActionRequest(id: "terminal.reload_config"), context: context)
    if case .unavailable(let refusal) = reload { XCTFail("Refused: \(refusal)") }

    pasteboard.clearContents()
    let copy = local.actionDispatcher.dispatch(
      ActionRequest(id: "diagnostics.copy_action_context"), context: context)
    XCTAssertEqual(
      copy, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context")))
    XCTAssertEqual(
      pasteboard.string(forType: .string), ShellActionContextFormatter.format(context))
  }

  func testForwardedWorkspaceKeepsThisMacsDiagnosticsAndOpenPaletteOut() async throws {
    let owner = FilesOwnerFixture(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))])
    let (_, graph) = try await makeRuntime(owner: owner)

    for id: ActionID in [
      "terminal.clear", "usage.show_report", "diagnostics.rebuild_indexes",
      "diagnostics.reset_file_search_index", "diagnostics.reset_session_restore",
    ] {
      XCTAssertFalse(graph.actionRegistry.contains(id: id), "\(id)")
    }
    XCTAssertTrue(graph.actionRegistry.contains(id: "diagnostics.copy_action_context"))
  }
}
