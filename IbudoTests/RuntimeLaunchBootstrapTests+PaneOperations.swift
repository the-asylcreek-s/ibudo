import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testPaneToggleMaximizeKeepsStoreAndSurfaceInSync() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()

    let maximizeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      maximizeResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID, "pane-1")
    XCTAssertTrue(surface.controller.isSplitZoomed)

    let restoreResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      restoreResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    XCTAssertNil(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID)
    XCTAssertFalse(surface.controller.isSplitZoomed)
  }

  func testRequiredPayloadPaneActionsDispatchThroughSurfaceMethods() throws {
    let (reorderRuntime, reorderSurface, reorderAdapter) =
      try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    XCTAssertEqual(
      reorderSurface.performMoveToSlot(
        paneContentID: "pane-2",
        targetSlotID: "slot-1",
        targetIndex: nil
      ),
      .succeeded
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: reorderRuntime), ["pane-1", "pane-2"])
    let reorderPrepareCallCount = reorderAdapter.prepareCallCount
    let reorderResult = reorderRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.reorder_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_index": .number(0),
        ]
      ),
      context: reorderRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      reorderResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.reorder_in_slot"))
    )
    Self.assertPaneContent(
      "pane-2",
      isRunningIn: reorderRuntime,
      preparedBy: reorderAdapter,
      unchangedFrom: reorderPrepareCallCount
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: reorderRuntime), ["pane-2", "pane-1"])
    XCTAssertEqual(Self.selectedContentID(in: "slot-1", runtime: reorderRuntime), "pane-2")
    XCTAssertEqual(
      reorderRuntime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID,
      "pane-2"
    )
    XCTAssertEqual(reorderAdapter.focusedPaneContentIDs, ["pane-2"])

    let (moveToSlotRuntime, _, moveToSlotAdapter) =
      try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    let moveToSlotPrepareCallCount = moveToSlotAdapter.prepareCallCount
    let moveToSlotResult = moveToSlotRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.move_to_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "target_slot_id": .string("slot-2"),
        ]
      ),
      context: moveToSlotRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      moveToSlotResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.move_to_slot"))
    )
    Self.assertPaneContent(
      "pane-1",
      isRunningIn: moveToSlotRuntime,
      preparedBy: moveToSlotAdapter,
      unchangedFrom: moveToSlotPrepareCallCount
    )
    XCTAssertNil(Self.slotRecord("slot-1", runtime: moveToSlotRuntime))
    XCTAssertEqual(
      Self.contentIDs(in: "slot-2", runtime: moveToSlotRuntime),
      ["pane-2", "pane-1"]
    )
    XCTAssertEqual(Self.selectedContentID(in: "slot-2", runtime: moveToSlotRuntime), "pane-1")
    XCTAssertEqual(
      moveToSlotRuntime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID,
      "pane-1"
    )
    XCTAssertEqual(moveToSlotAdapter.focusedPaneContentIDs, ["pane-1"])

    let (splitWithPaneRuntime, _, splitWithPaneAdapter) =
      try Self.runtimeWithSplitSurfaceAndTerminalAdapter()
    let splitWithPanePrepareCallCount = splitWithPaneAdapter.prepareCallCount
    let splitWithPaneResult = splitWithPaneRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_slot_id": .string("slot-1"),
          "edge": .string("right"),
        ]
      ),
      context: splitWithPaneRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      splitWithPaneResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_with_pane"))
    )
    Self.assertPaneContent(
      "pane-2",
      isRunningIn: splitWithPaneRuntime,
      preparedBy: splitWithPaneAdapter,
      unchangedFrom: splitWithPanePrepareCallCount
    )
    XCTAssertEqual(
      splitWithPaneRuntime.workspaceTabStore.selectedTab?.layoutState.slotRecords.count,
      2
    )
    XCTAssertEqual(
      splitWithPaneRuntime.workspaceTabStore.selectedTab?.layoutState.root.leafSlotIDs,
      ["slot-1", "slot-3"]
    )
    XCTAssertEqual(Self.contentIDs(in: "slot-1", runtime: splitWithPaneRuntime), ["pane-1"])
    XCTAssertEqual(Self.contentIDs(in: "slot-3", runtime: splitWithPaneRuntime), ["pane-2"])
    XCTAssertEqual(Self.selectedContentID(in: "slot-3", runtime: splitWithPaneRuntime), "pane-2")
    XCTAssertEqual(
      splitWithPaneRuntime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID,
      "pane-2"
    )
    XCTAssertEqual(splitWithPaneAdapter.focusedPaneContentIDs, ["pane-2"])
  }

  private static func runtimeWithSplitSurfaceAndTerminalAdapter() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    adapter: RecordingRuntimeMetadataTerminalAdapter
  ) {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface, adapter)
  }

  private static func slotRecord(
    _ slotID: PaneSlotID,
    runtime: IbudoRuntime
  ) -> PaneSlotRecord? {
    runtime.workspaceTabStore.selectedTab?.layoutState.slotRecords.first { $0.id == slotID }
  }

  private static func contentIDs(
    in slotID: PaneSlotID,
    runtime: IbudoRuntime
  ) -> [PaneContentID]? {
    slotRecord(slotID, runtime: runtime)?.contentIDs
  }

  private static func selectedContentID(
    in slotID: PaneSlotID,
    runtime: IbudoRuntime
  ) -> PaneContentID? {
    slotRecord(slotID, runtime: runtime)?.selectedContentID
  }

  private static func assertPaneContent(
    _ paneContentID: PaneContentID,
    isRunningIn runtime: IbudoRuntime,
    preparedBy adapter: RecordingRuntimeMetadataTerminalAdapter,
    unchangedFrom prepareCallCount: Int,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(adapter.prepareCallCount, prepareCallCount, file: file, line: line)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: paneContentID)?.paneContentID,
      paneContentID,
      file: file,
      line: line
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: paneContentID)?.state,
      .running,
      file: file,
      line: line
    )
    XCTAssertTrue(
      runtime.workspaceTabStore.selectedTab?.paneContents.contains {
        $0.id == paneContentID
      } == true,
      file: file,
      line: line
    )
  }
}
