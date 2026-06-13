import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import Ibudo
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
    let reorderRuntime = try Self.runtimeWithSplitSurface().runtime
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

    let moveToSlotRuntime = try Self.runtimeWithSplitSurface().runtime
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

    let splitWithPaneRuntime = try Self.runtimeWithSplitSurface().runtime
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
  }
}
