import Bonsplit
import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension AppShellBonsplitLayoutAdapterTests {
  func testInitialSurfaceCleansWelcomeTabAndMapsOnePane() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let focusedPaneID = try XCTUnwrap(surface.controller.focusedPaneId)

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(surface.controller.selectedTab(inPane: focusedPaneID)?.kind, "terminal")
  }

  func testPasteLoadingSurvivesTopologyRebuild() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    surface.setPaneContentLoading("pane-1", isLoading: true)
    let now = Date(timeIntervalSince1970: 1)
    let split = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1", axis: .horizontal, ratio: 0.5,
          first: .leaf(slotID: "slot-1"), second: .leaf(slotID: "slot-2"))),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1", contentIDs: ["pane-1"], selectedContentID: "pane-1", createdAt: now,
          updatedAt: now),
        PaneSlotRecord(
          id: "slot-2", contentIDs: ["pane-2"], selectedContentID: "pane-2", createdAt: now,
          updatedAt: now),
      ])

    surface.installRestoredTab(
      WorkspaceTabRecord(
        id: "tab-1", displayIndex: 1, fallbackTitle: "Terminal 1", layoutState: split,
        paneContents: ["pane-1", "pane-2"].enumerated().map { index, id in
          PaneContentRecord(
            id: PaneContentID(id), displayIndex: index + 1, kind: .terminal,
            fallbackTitle: "Terminal \(index + 1)")
        },
        focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1"),
        createdAt: now, updatedAt: now))

    XCTAssertEqual(surface.ibudoPaneCount, 2)
    let loadingTab = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let otherTab = try XCTUnwrap(surface.tabID(for: "pane-2"))
    XCTAssertEqual(surface.controller.tab(loadingTab)?.isLoading, true)
    XCTAssertEqual(surface.controller.tab(otherTab)?.isLoading, false)
  }

  func testRenderRequestsExposeOnlyTheSelectedKeptAliveTabAsVisible() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let initialTabID = try XCTUnwrap(surface.controller.selectedTab(inPane: paneID)?.id)
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let addedTabID = try XCTUnwrap(surface.controller.selectedTab(inPane: paneID)?.id)
    surface.controller.selectTab(initialTabID)

    XCTAssertTrue(try XCTUnwrap(surface.renderRequest(for: initialTabID, in: paneID)).isVisible)
    XCTAssertFalse(try XCTUnwrap(surface.renderRequest(for: addedTabID, in: paneID)).isVisible)
  }

  func testSurfaceUsesClearBonsplitLocalBackdrops() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let appearance = surface.controller.configuration.appearance

    XCTAssertTrue(appearance.usesSharedBackdrop)
    XCTAssertEqual(appearance.chromeColors.backgroundHex, IbudoTheme.backgroundHex)
    XCTAssertEqual(appearance.chromeColors.tabBarBackgroundHex, "#00000000")
    XCTAssertEqual(appearance.chromeColors.splitButtonBackdropHex, "#00000000")
    XCTAssertEqual(appearance.chromeColors.paneBackgroundHex, "#00000000")
  }

  func testBonsplitConfigurationHidesBundledSplitButtonsButAllowsProgrammaticSplits() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let appearance = surface.controller.configuration.appearance

    XCTAssertFalse(appearance.showSplitButtons)
    XCTAssertTrue(appearance.showContextMenus)
    XCTAssertTrue(surface.controller.configuration.allowSplits)
    XCTAssertFalse(surface.controller.configuration.allowTabReordering)
    XCTAssertFalse(surface.controller.configuration.allowCrossPaneTabMove)
  }

  func testVisibleSplitControlsDispatchActionsWithWorkspaceTabAndPaneIDs() {
    let cases: [(ActionID, (BonsplitWorkspaceTabSurface) -> ActionDispatchResult)] = [
      ("pane.split_right", { $0.requestSplitRightFromVisibleControl(paneContentID: "pane-1") }),
      ("pane.split_down", { $0.requestSplitDownFromVisibleControl(paneContentID: "pane-1") }),
    ]

    for (actionID, requestSplit) in cases {
      XCTContext.runActivity(named: actionID.rawValue) { _ in
        let recorder = ActionDispatchRecorder()
        let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()

        _ = requestSplit(surface)

        XCTAssertEqual(recorder.requests.map(\.id), [actionID])
        XCTAssertEqual(recorder.requests.first?.payload["workspace_tab_id"], .string("tab-1"))
        XCTAssertEqual(recorder.requests.first?.payload["pane_id"], .string("pane-1"))
      }
    }
  }

  func testRejectedVisibleSplitRightRequestDoesNotMutateMappings() {
    let recorder = ActionDispatchRecorder(
      result: .unavailable(
        ActionUnavailable(reason: "rejected", diagnosticCode: "pane_action_rejected"))
    )
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    let before = surface.mappedTabCount

    let result = surface.requestSplitRightFromVisibleControl(paneContentID: "pane-1")

    XCTAssertEqual(
      result,
      ActionDispatchResult.unavailable(
        ActionUnavailable(reason: "rejected", diagnosticCode: "pane_action_rejected")
      )
    )
    XCTAssertEqual(surface.mappedTabCount, before)
  }

  func testBonsplitChromeRequestsDispatchActionsAndSuppressDefaultMutation() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    let selectAllowsDefault = surface.controller.onTabSelectRequest?(tabID, paneID)
    let closeAllowsDefault = surface.controller.onTabCloseRequest?(tabID, paneID)
    let focusAllowsDefault = surface.controller.onPaneFocusRequest?(paneID)
    let zoomAllowsDefault = surface.controller.onPaneZoomRequest?(paneID)

    XCTAssertEqual(
      recorder.requests.map(\.id),
      [
        ActionID("pane.focus"),
        ActionID("pane.close"),
        ActionID("pane.focus"),
        ActionID("pane.toggle_maximize"),
      ]
    )
    XCTAssertEqual(
      recorder.requests.map { $0.payload["workspace_tab_id"] },
      Array(repeating: .string("tab-1"), count: 4))
    XCTAssertEqual(
      recorder.requests.map { $0.payload["pane_id"] }, Array(repeating: .string("pane-1"), count: 4)
    )
    XCTAssertEqual(selectAllowsDefault, false)
    XCTAssertEqual(closeAllowsDefault, false)
    XCTAssertEqual(focusAllowsDefault, false)
    XCTAssertEqual(zoomAllowsDefault, false)
  }

  func testTabContextMenuDispatchesPaneActions() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)

    for action in [TabContextAction.clearName, .moveToLeftPane, .moveToRightPane, .toggleZoom, .togglePin] {
      surface.controller.requestTabContextAction(action, for: tabID, inPane: paneID)
    }

    XCTAssertEqual(
      recorder.requests.map(\.id),
      ["pane.clear_title", "pane.move_left", "pane.move_right", "pane.toggle_maximize"])
    XCTAssertEqual(
      recorder.requests.map { $0.payload["pane_id"] }, Array(repeating: .string("pane-1"), count: 4))
  }

  func testPaneReferenceIsScopedToTheOwningServer() {
    let surface = BonsplitSurfaceHarness(dispatchAction: ActionDispatchRecorder().dispatch)
      .makeSurface()

    XCTAssertEqual(surface.paneReference(for: "pane-1"), "pane:pane-1")
    surface.paneOwnerServerID = { "0123abcd" }
    XCTAssertEqual(surface.paneReference(for: "pane-1"), "0123abcd/pane:pane-1")
  }

  func testLocalSameSlotDropDispatchesReorderInSlot() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    surface.stack("pane-2", onto: "slot-1")

    let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let handled = surface.controller.onLocalTabDrop?(
      .init(
        tabId: draggedTabID,
        sourcePaneId: sourcePaneID,
        destination: .insert(targetPane: sourcePaneID, targetIndex: 0)
      )
    )

    XCTAssertEqual(handled, true)
    XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.reorder_in_slot")])
    XCTAssertEqual(recorder.requests[0].payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(recorder.requests[0].payload["pane_id"], .string("pane-2"))
    XCTAssertEqual(recorder.requests[0].payload["target_index"], .number(0))
  }

  func testLocalCrossSlotDropDispatchesMoveToSlot() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")

    let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let targetPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let handled = surface.controller.onLocalTabDrop?(
      .init(
        tabId: draggedTabID,
        sourcePaneId: sourcePaneID,
        destination: .insert(targetPane: targetPaneID, targetIndex: 0)
      )
    )

    XCTAssertEqual(handled, true)
    XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.move_to_slot")])
    XCTAssertEqual(recorder.requests[0].payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(recorder.requests[0].payload["pane_id"], .string("pane-1"))
    XCTAssertEqual(recorder.requests[0].payload["target_slot_id"], .string("slot-2"))
    XCTAssertEqual(recorder.requests[0].payload["target_index"], .number(0))
  }

  func testLocalCenterPaneDropDispatchesMoveToSlotWithoutTargetIndex() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")

    let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let targetPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let handled = surface.controller.onLocalTabDrop?(
      .init(
        tabId: draggedTabID,
        sourcePaneId: sourcePaneID,
        destination: .insert(targetPane: targetPaneID, targetIndex: nil)
      )
    )

    XCTAssertEqual(handled, true)
    XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.move_to_slot")])
    XCTAssertEqual(recorder.requests[0].payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(recorder.requests[0].payload["pane_id"], .string("pane-1"))
    XCTAssertEqual(recorder.requests[0].payload["target_slot_id"], .string("slot-2"))
    XCTAssertNil(recorder.requests[0].payload["target_index"])
  }

  func testLocalEdgeDropsDispatchSplitWithPane() throws {
    let cases: [(BonsplitController.LocalTabDropEdge, String)] = [
      (.left, "left"),
      (.right, "right"),
      (.up, "up"),
      (.down, "down"),
    ]

    for (dropEdge, payloadEdge) in cases {
      let recorder = ActionDispatchRecorder()
      let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
      _ = surface.performSplitRight(targetPaneContentID: "pane-1")

      let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
      let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
      let targetPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
      let handled = surface.controller.onLocalTabDrop?(
        .init(
          tabId: draggedTabID,
          sourcePaneId: sourcePaneID,
          destination: .split(targetPane: targetPaneID, edge: dropEdge)
        )
      )

      XCTAssertEqual(handled, true)
      XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.split_with_pane")])
      XCTAssertEqual(recorder.requests[0].payload["workspace_tab_id"], .string("tab-1"))
      XCTAssertEqual(recorder.requests[0].payload["pane_id"], .string("pane-2"))
      XCTAssertEqual(recorder.requests[0].payload["target_slot_id"], .string("slot-1"))
      XCTAssertEqual(recorder.requests[0].payload["edge"], .string(payloadEdge))
    }
  }

  func testSinglePaneSelfEdgeDropHandlesWithoutDispatchOrMutation() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    let before = BonsplitSurfaceSnapshot(surface)

    let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let handled = surface.controller.onLocalTabDrop?(
      .init(
        tabId: draggedTabID,
        sourcePaneId: sourcePaneID,
        destination: .split(targetPane: sourcePaneID, edge: .right)
      )
    )

    XCTAssertEqual(handled, true)
    XCTAssertEqual(recorder.requests, [])
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
  }

  func testRejectedLocalDropPreservesState() throws {
    let rejectedResults: [ActionDispatchResult] = [
      .unavailable(ActionUnavailable(reason: "unavailable", diagnosticCode: "unavailable")),
      .failed(
        ActionDispatchFailure(
          message: "failed",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "pane.move_to_slot",
            domain: .system,
            severity: .error,
            recovery: .degraded,
            message: "failed",
            diagnosticCode: "failed"
          )
        )
      ),
      .requiresConfirmation(
        ActionConfirmationPrompt(title: "Confirm", message: "Continue?", destructive: false)
      ),
    ]

    for result in rejectedResults {
      let recorder = ActionDispatchRecorder(result: result)
      let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
      _ = surface.performSplitRight(targetPaneContentID: "pane-1")
      let before = BonsplitSurfaceSnapshot(surface)

      let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
      let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
      let targetPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
      let handled = surface.controller.onLocalTabDrop?(
        .init(
          tabId: draggedTabID,
          sourcePaneId: sourcePaneID,
          destination: .insert(targetPane: targetPaneID, targetIndex: nil)
        )
      )

      XCTAssertEqual(handled, true)
      XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
      XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.move_to_slot")])
    }
  }

  func testDefaultUnavailableLocalDropPreservesState() throws {
    let surface = BonsplitSurfaceHarness().makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let before = BonsplitSurfaceSnapshot(surface)

    let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let targetPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let handled = surface.controller.onLocalTabDrop?(
      .init(
        tabId: draggedTabID,
        sourcePaneId: sourcePaneID,
        destination: .insert(targetPane: targetPaneID, targetIndex: nil)
      )
    )

    XCTAssertEqual(handled, true)
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
  }

  func testInvalidLocalDropIDsRejectWithoutDispatch() throws {
    let cases: [(invalidTab: Bool, invalidSourcePane: Bool, invalidTargetPane: Bool)] = [
      (true, false, false),
      (false, true, false),
      (false, false, true),
    ]

    for testCase in cases {
      let recorder = ActionDispatchRecorder()
      let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
      _ = surface.performSplitRight(targetPaneContentID: "pane-1")
      let before = BonsplitSurfaceSnapshot(surface)

      let tabID = testCase.invalidTab ? TabID() : try XCTUnwrap(surface.tabID(for: "pane-1"))
      let sourcePaneID =
        testCase.invalidSourcePane ? PaneID() : try XCTUnwrap(surface.paneID(for: "pane-1"))
      let targetPaneID =
        testCase.invalidTargetPane ? PaneID() : try XCTUnwrap(surface.paneID(for: "pane-2"))
      let handled = surface.controller.onLocalTabDrop?(
        .init(
          tabId: tabID,
          sourcePaneId: sourcePaneID,
          destination: .insert(targetPane: targetPaneID, targetIndex: 0)
        )
      )

      XCTAssertEqual(handled, true)
      XCTAssertEqual(recorder.requests, [])
      XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    }
  }

  func testSameSlotNilInsertRejectsWithoutDispatchOrMutation() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    surface.stack("pane-2", onto: "slot-1")
    let before = BonsplitSurfaceSnapshot(surface)

    let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let handled = surface.controller.onLocalTabDrop?(
      .init(
        tabId: draggedTabID,
        sourcePaneId: sourcePaneID,
        destination: .insert(targetPane: sourcePaneID, targetIndex: nil)
      )
    )

    XCTAssertEqual(handled, true)
    XCTAssertEqual(recorder.requests, [])
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
  }

  func testSameSlotNoOpIndexesHandleWithoutDispatchOrMutation() throws {
    for offset in [0, 1] {
      let recorder = ActionDispatchRecorder()
      let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
      _ = surface.performSplitRight(targetPaneContentID: "pane-1")
      surface.stack("pane-2", onto: "slot-1")
      let before = BonsplitSurfaceSnapshot(surface)

      let draggedTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
      let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
      let sourceIndex = try XCTUnwrap(surface.sourceIndex(for: draggedTabID, in: sourcePaneID))
      let handled = surface.controller.onLocalTabDrop?(
        .init(
          tabId: draggedTabID,
          sourcePaneId: sourcePaneID,
          destination: .insert(targetPane: sourcePaneID, targetIndex: sourceIndex + offset)
        )
      )

      XCTAssertEqual(handled, true)
      XCTAssertEqual(recorder.requests, [])
      XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    }
  }

  func testExternalTabDropIsRejectedWithoutDispatch() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)
    let paneID = try XCTUnwrap(surface.controller.focusedPaneId)
    let onExternalTabDrop = try XCTUnwrap(surface.controller.onExternalTabDrop)

    let handled = onExternalTabDrop(
      .init(
        tabId: tabID,
        sourcePaneId: paneID,
        destination: .insert(targetPane: paneID, targetIndex: 0)
      )
    )

    XCTAssertEqual(handled, false)
    XCTAssertEqual(recorder.requests, [])
  }

}

extension BonsplitWorkspaceTabSurface {
  /// Stacks the pane in another slot through Bonsplit, as a drop would, without the server.
  fileprivate func stack(_ content: PaneContentID, onto slot: PaneSlotID) {
    guard let tab = tabID(for: content), let pane = sourcePaneID(for: slot) else { return }
    _ = controller.moveTab(tab, toPane: pane, atIndex: nil)
    pruneClosedPaneMappings()
  }
}
