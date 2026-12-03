import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testWorkspacesScopeSwitchesOnEnterAndOffersRenameAndDeleteOnTheActionList() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let feature = try XCTUnwrap(runtime.workspaceStore.workspaces.first { !$0.isDefault })
    let palette = runtime.commandPaletteController

    let context = runtime.currentActionContext()
    // The root list shows workspace rows; the Commands scope leaves them to their own scope.
    palette.open(context: context)
    palette.updateQuery("Switch to")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.contains(where: PaletteScopes.isWorkspaceRow))
    palette.close()
    _ = runtime.actionDispatcher.dispatch(ActionRequest(id: "palette.scope.commands"), context: context)
    palette.updateQuery("Switch to")
    await palette.waitForPendingSearchForTesting()
    XCTAssertFalse(palette.flatRows.contains(where: PaletteScopes.isWorkspaceRow))
    palette.close()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(ActionRequest(id: "palette.scope.workspaces"), context: context),
      .succeeded(ActionDispatchReceipt(actionID: "palette.scope.workspaces")))
    palette.updateQuery("Feature")
    await palette.waitForPendingSearchForTesting()
    let row = try XCTUnwrap(palette.selectedRow)
    XCTAssertEqual(row.primaryAction.actionID, "workspace.select")
    XCTAssertEqual(
      row.secondaryActions.compactMap(\.actionID), ["workspace.open_rename_modal", "workspace.delete"])

    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, feature.id)

    // The default workspace is protected: it switches but has no row actions.
    palette.close()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "palette.scope.workspaces"), context: runtime.currentActionContext())
    palette.updateQuery("Switch to")
    await palette.waitForPendingSearchForTesting()
    let protected = try XCTUnwrap(
      palette.flatRows.first { $0.secondaryActions.isEmpty && PaletteScopes.isWorkspaceRow($0) })
    XCTAssertEqual(protected.primaryAction.actionID, "workspace.select")
    palette.close()
  }
}
