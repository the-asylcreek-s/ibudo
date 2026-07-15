import Bonsplit
import CoreGraphics
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellBonsplitLayoutAdapterTests: XCTestCase {
  func testInitialSurfaceCleansWelcomeTabAndMapsOnePane() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let focusedPaneID = try XCTUnwrap(surface.controller.focusedPaneId)

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(surface.controller.selectedTab(inPane: focusedPaneID)?.kind, "terminal")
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
    XCTAssertFalse(appearance.showContextMenus)
    XCTAssertTrue(surface.controller.configuration.allowSplits)
    XCTAssertFalse(surface.controller.configuration.allowTabReordering)
    XCTAssertFalse(surface.controller.configuration.allowCrossPaneTabMove)
  }

  func testVisibleSplitRightControlDispatchesSplitRightActionWithWorkspaceTabAndPaneIDs() {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()

    _ = surface.requestSplitRightFromVisibleControl(paneContentID: "pane-1")

    XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.split_right")])
    XCTAssertEqual(recorder.requests[0].payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(recorder.requests[0].payload["pane_id"], .string("pane-1"))
  }

  func testVisibleSplitDownControlDispatchesSplitDownActionWithWorkspaceTabAndPaneIDs() {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()

    _ = surface.requestSplitDownFromVisibleControl(paneContentID: "pane-1")

    XCTAssertEqual(recorder.requests.map(\.id), [ActionID("pane.split_down")])
    XCTAssertEqual(recorder.requests[0].payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(recorder.requests[0].payload["pane_id"], .string("pane-1"))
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

  func testLocalSameSlotDropDispatchesReorderInSlot() throws {
    let recorder = ActionDispatchRecorder()
    let surface = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch).makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    _ = surface.performMoveToSlot(paneContentID: "pane-2", targetSlotID: "slot-1", targetIndex: nil)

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
    _ = surface.performMoveToSlot(paneContentID: "pane-2", targetSlotID: "slot-1", targetIndex: nil)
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
      _ = surface.performMoveToSlot(
        paneContentID: "pane-2",
        targetSlotID: "slot-1",
        targetIndex: nil
      )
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

  func testNoPlaceholderExistsForUnmappedWelcomeTabs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertNil(surface.placeholderItem(for: TabID()))
  }

  func testSplitRightCreatesTwoIbudoPaneSlotsAndHorizontalSnapshot() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs), ["pane-1", "pane-2"])

    guard case .split(let branch) = harness.appliedSnapshots.last?.root else {
      return XCTFail("Expected split root")
    }
    XCTAssertEqual(branch.axis, .horizontal)
    XCTAssertEqual(branch.ratio, 0.5, accuracy: 0.001)
    XCTAssertEqual(branch.first.leafSlotID, "slot-1")
    XCTAssertEqual(branch.second.leafSlotID, "slot-2")
  }

  func testSplitRightFocusesCreatedPaneContent() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
  }

  func testSplitPreservesExistingSlotCreationTimestamp() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.first { $0.id == "slot-1" }?.createdAt,
      Date(timeIntervalSince1970: 1)
    )
    XCTAssertNotEqual(
      harness.appliedSnapshots.last?.slotRecords.first { $0.id == "slot-2" }?.createdAt,
      Date(timeIntervalSince1970: 0)
    )
  }

  func testSplitDownCreatesVerticalBranch() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitDown(from: surface.controller.focusedPaneId!)

    guard case .split(let branch) = harness.appliedSnapshots.last?.root else {
      return XCTFail("Expected split root")
    }
    XCTAssertEqual(branch.axis, .vertical)
    XCTAssertEqual(branch.ratio, 0.5, accuracy: 0.001)
    XCTAssertEqual(branch.first.leafSlotID, "slot-1")
    XCTAssertEqual(branch.second.leafSlotID, "slot-2")
  }

  func testNestedSplitPreservesExistingContentIDs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)
    let originalTabIDs = Set(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs) ?? [])
    surface.splitDown(from: surface.controller.focusedPaneId!)

    let contentIDs = Set(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs) ?? [])
    XCTAssertTrue(contentIDs.isSuperset(of: originalTabIDs))
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2", "slot-3"])
  }

  func testNestedDividerResizeClampsAndPreservesIbudoIDs() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    surface.controller.setContainerFrame(CGRect(x: 0, y: 0, width: 900, height: 600))

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitDown(from: surface.controller.focusedPaneId!)
    surface.reconcile()

    guard
      let beforeResize = harness.appliedSnapshots.last,
      case .split(let rootBeforeResize) = beforeResize.root,
      case .split(let nestedBeforeResize) = rootBeforeResize.second,
      let splitID = UUID(uuidString: nestedBeforeResize.id)
    else {
      return XCTFail("Expected nested split before resize")
    }

    let slotIDsBeforeResize = beforeResize.slotRecords.map(\.id)
    let contentIDsBeforeResize = beforeResize.slotRecords.flatMap(\.contentIDs)
    let framesBeforeResize = beforeResize.lastGeometrySnapshot?.frames ?? []

    XCTAssertTrue(surface.controller.setDividerPosition(0.95, forSplit: splitID))
    surface.reconcile()

    guard
      let afterResize = harness.appliedSnapshots.last,
      case .split(let rootAfterResize) = afterResize.root,
      case .split(let nestedAfterResize) = rootAfterResize.second
    else {
      return XCTFail("Expected nested split after resize")
    }

    XCTAssertEqual(nestedAfterResize.ratio, 0.9, accuracy: 0.001)
    XCTAssertEqual(afterResize.slotRecords.map(\.id), slotIDsBeforeResize)
    XCTAssertEqual(afterResize.slotRecords.flatMap(\.contentIDs), contentIDsBeforeResize)
    XCTAssertNotEqual(afterResize.lastGeometrySnapshot?.frames, framesBeforeResize)
  }

  func testFocusReconcileSetsSelectedSlotToFocusedBonsplitPane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    surface.controller.focusPane(firstPane)
    surface.reconcile()

    XCTAssertEqual(harness.appliedSnapshots.last?.selectedSlotID, "slot-1")
  }

  func testBonsplitFocusCallbackFocusesSelectedPaneContent() {
    let recorder = ActionDispatchRecorder()
    let harness = BonsplitSurfaceHarness(dispatchAction: recorder.dispatch)
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    let focusedCountBefore = harness.focusedPaneContentIDs.count
    let requestCountBefore = recorder.requests.count
    surface.controller.focusPane(firstPane)

    XCTAssertEqual(recorder.requests.count, requestCountBefore + 1)
    let request = recorder.requests[requestCountBefore]
    XCTAssertEqual(request.id, "pane.focus")
    XCTAssertEqual(request.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(request.payload["pane_id"], .string("pane-1"))
    XCTAssertEqual(harness.focusedPaneContentIDs.count, focusedCountBefore)
  }

  func testBonsplitPaneCloseClosesSelectedPaneContentThroughStorePath() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let firstPane = surface.controller.focusedPaneId!
    surface.splitRight(from: firstPane)
    let closingPane = surface.controller.focusedPaneId!

    XCTAssertTrue(surface.controller.closePane(closingPane))

    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
  }

  func testBonsplitTabCloseClosesMappedPaneContentThroughStorePath() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitRight(from: surface.controller.focusedPaneId!)
    let closingTab = surface.controller.allTabIds.first {
      surface.placeholderItem(for: $0)?.id == "pane-2"
    }!

    XCTAssertTrue(surface.controller.closeTab(closingTab))

    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
  }

  func testBonsplitTabCloseVetoesLastPaneWhenStoreRejectsClose() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    harness.closeResult = .lastPaneRejected

    XCTAssertFalse(surface.controller.closeTab(surface.controller.allTabIds[0]))

    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
  }

  func testRecordsSplitAndValidationFailureCallbacks() {
    let harness = BonsplitSurfaceHarness()
    let recorder = RecordingPaneLayoutLifecycleRecorder()
    let surface = harness.makeSurface(layoutLifecycleRecorder: recorder)
    let now = Date(timeIntervalSince1970: 1)
    surface.programmaticSplitSuppressionNow = { now }
    harness.applyResult = .rejected("invalid_layout")

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())

    XCTAssertEqual(
      recorder.events,
      [
        "split_right:slot-1:slot-2:pane-2:split",
        "reconcile:slot-2:2",
        "validation_failed:slot-2:2:invalid_layout",
      ])
  }

  func testRejectedSplitRollsBackSurfaceToAcceptedLayout() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    harness.applyResult = .rejected("invalid_layout")

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)

    harness.applyResult = .applied("tab-1")
    surface.reconcile()

    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1"])
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs), ["pane-1"])
    XCTAssertEqual(harness.appliedSnapshots.last?.root.leafSlotID, "slot-1")
  }

  func testTabNotFoundSplitRollsBackSurfaceToAcceptedLayout() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    harness.applyResult = .tabNotFound("tab-missing")

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(harness.focusedPaneContentIDs, [])
  }

  func testStaleFocusCallbackRecordsIgnoredFocusFailure() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    surface.splitTabBar(surface.controller, didFocusPane: PaneID())

    XCTAssertEqual(harness.ignoredFocusCallbacks.map(\.diagnosticSlotID), [nil])
    XCTAssertEqual(harness.focusedPaneContentIDs, [])
  }

  func testSnapshotConversionKeepsDuplicatePaneTitlesMappedToDistinctContent() {
    let harness = BonsplitSurfaceHarness()
    harness.reservedTitleOverride = "Terminal"
    let surface = harness.makeSurface(initialTitleOverride: "Terminal")

    surface.splitRight(from: surface.controller.focusedPaneId!)

    XCTAssertEqual(
      surface.controller.allTabIds.compactMap(surface.placeholderItem(for:)).map(\.title),
      [
        "Terminal",
        "Terminal",
      ])
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.map(\.contentIDs),
      [
        ["pane-1"],
        ["pane-2"],
      ])
  }

  func testRapidProgrammaticSplitsDoNotSuppressLaterGeometryReconcile() {
    let harness = BonsplitSurfaceHarness()
    let recorder = RecordingPaneLayoutLifecycleRecorder()
    let surface = harness.makeSurface(layoutLifecycleRecorder: recorder)
    var now = Date(timeIntervalSince1970: 1)
    surface.programmaticSplitSuppressionNow = { now }

    surface.splitRight(from: surface.controller.focusedPaneId!)
    surface.splitDown(from: surface.controller.focusedPaneId!)

    let eventCountAfterProgrammaticSplits = recorder.events.count
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())
    XCTAssertEqual(recorder.events.count, eventCountAfterProgrammaticSplits)

    now.addTimeInterval(0.25)
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())

    XCTAssertEqual(recorder.events.count, eventCountAfterProgrammaticSplits + 1)
    XCTAssertEqual(recorder.events.last, "reconcile:slot-3:3")
  }

  func testSplitRightOperationCreatesAndFocusesNewPane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
  }

  func testFocusInSlotSelectsSecondVisibleTab() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))

    let result = surface.performFocusInSlot(index: 2, from: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-2")
  }

  func testFocusInSlotFollowsVisibleOrderAfterSameSlotReorder() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let paneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let thirdTabID = try XCTUnwrap(surface.tabID(for: "pane-3"))

    XCTAssertTrue(surface.controller.reorderTab(thirdTabID, toIndex: 0))
    let result = surface.performFocusInSlot(index: 1, from: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-3")
    XCTAssertEqual(surface.controller.tabs(inPane: paneID).first?.id, thirdTabID)
  }

  func testFocusInSlotNineWithFewerThanNineTabsIsUnavailableWithoutMutation() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let before = BonsplitSurfaceSnapshot(surface)
    let focusedCountBefore = harness.focusedPaneContentIDs.count

    let result = surface.performFocusInSlot(index: 9, from: "pane-1")

    XCTAssertEqual(result, .unavailable("pane_slot_index_not_found"))
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    XCTAssertEqual(harness.focusedPaneContentIDs.count, focusedCountBefore)
  }

  func testFocusInSlotNineSelectsNinthPaneContent() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    for _ in 2...9 {
      _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    }

    let result = surface.performFocusInSlot(index: 9, from: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(harness.focusedPaneContentIDs.last, "pane-9")
  }

  func testFocusInSlotMissingTabMapEntryIsUnavailableWithoutMutation() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = try XCTUnwrap(harness.appendPaneContent(to: surface, slotID: "slot-1"))
    let secondTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    surface.tabIDMap[secondTabID] = nil
    let before = BonsplitSurfaceSnapshot(surface)
    let focusedCountBefore = harness.focusedPaneContentIDs.count

    let result = surface.performFocusInSlot(index: 2, from: "pane-1")

    XCTAssertEqual(result, .unavailable("pane_tab_not_found"))
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    XCTAssertEqual(harness.focusedPaneContentIDs.count, focusedCountBefore)
  }

  func testCloseRemovesMappingsAndControllerTabForNonLastPaneAndRejectsLastPane() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")

    let closeResult = surface.performClose(paneContentID: "pane-2")
    XCTAssertEqual(closeResult, .succeeded)
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])

    harness.closeResult = .lastPaneRejected
    let lastCloseResult = surface.performClose(paneContentID: "pane-1")
    XCTAssertEqual(lastCloseResult, .unavailable("last_pane_rejected"))
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 1)
    XCTAssertEqual(harness.closedPaneContentIDs, ["pane-2"])
  }

  func testMoveToSlotPreservesPaneContentIDAndRemovesCollapsedSourceSlotMapping() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let result = surface.performMoveToSlot(
      paneContentID: "pane-1",
      targetSlotID: "slot-2",
      targetIndex: nil
    )

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(
      Set(
        surface.controller.allTabIds.compactMap { surface.placeholderItem(for: $0)?.id }.map(
          \.rawValue)),
      Set(["pane-1", "pane-2"]))
    XCTAssertEqual(surface.ibudoPaneCount, 1)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertFalse(surface.paneIDMap.values.contains("slot-1"))
    XCTAssertEqual(Set(surface.paneIDMap.values), Set([PaneSlotID("slot-2")]))
  }

  func testSplitWithPaneMovingOnlyTabRemovesCollapsedSourceSlotMapping() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let result = surface.performSplitWithPane(
      paneContentID: "pane-1",
      targetSlotID: "slot-2",
      edge: .right
    )

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(
      Set(
        surface.controller.allTabIds.compactMap { surface.placeholderItem(for: $0)?.id }.map(
          \.rawValue)),
      Set(["pane-1", "pane-2"]))
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allPaneIds.count, 2)
    XCTAssertFalse(surface.paneIDMap.values.contains("slot-1"))
    XCTAssertEqual(
      Set(surface.paneIDMap.values), Set([PaneSlotID("slot-2"), PaneSlotID("slot-3")]))
  }

  func testRejectedMoveToSlotRestoresSourcePaneWhenMoveCollapsesIt() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let before = BonsplitSurfaceSnapshot(surface)

    harness.applyResult = .rejected("invalid_layout")
    let result = surface.performMoveToSlot(
      paneContentID: "pane-1",
      targetSlotID: "slot-2",
      targetIndex: nil
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))
    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(surface.mappedTabCount, 2)
    XCTAssertEqual(surface.controller.allPaneIds.count, 2)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)

    harness.applyResult = .applied("tab-1")
    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      harness.appliedSnapshots.last?.slotRecords.map(\.contentIDs),
      [[PaneContentID("pane-1")], [PaneContentID("pane-2")]]
    )
  }

  func testPostOptimisticRejectedMoveToSlotRestoresAcceptedLayoutState() throws {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    let appendedPaneContentID = try XCTUnwrap(
      harness.appendPaneContent(to: surface, slotID: "slot-1"))
    XCTAssertEqual(appendedPaneContentID, "pane-2")
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let before = BonsplitSurfaceSnapshot(surface)
    let acceptedLayoutState = try XCTUnwrap(harness.persistedLayoutState)
    let sourcePaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    XCTAssertEqual(surface.controller.tabs(inPane: sourcePaneID).count, 2)

    harness.applyResults = [
      .applied("tab-1"),
      .rejected("invalid_layout"),
      .applied("tab-1"),
    ]
    let result = surface.performMoveToSlot(
      paneContentID: "pane-1",
      targetSlotID: "slot-3",
      targetIndex: nil
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))
    XCTAssertEqual(BonsplitSurfaceSnapshot(surface), before)
    XCTAssertEqual(harness.persistedLayoutState?.root, acceptedLayoutState.root)
    XCTAssertEqual(harness.persistedLayoutState?.selectedSlotID, acceptedLayoutState.selectedSlotID)
    XCTAssertEqual(
      harness.persistedLayoutState?.slotRecords.map(\.id),
      acceptedLayoutState.slotRecords.map(\.id)
    )
    XCTAssertEqual(
      harness.persistedLayoutState?.slotRecords.map(\.contentIDs),
      acceptedLayoutState.slotRecords.map(\.contentIDs)
    )
    XCTAssertEqual(
      harness.persistedLayoutState?.slotRecords.map(\.selectedContentID),
      acceptedLayoutState.slotRecords.map(\.selectedContentID)
    )
  }

  func testRejectedSplitWithPaneLeavesMappedTabCountUnchanged() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    let beforeTabCount = surface.mappedTabCount

    harness.applyResult = .rejected("invalid_layout")
    let result = surface.performSplitWithPane(
      paneContentID: "pane-2",
      targetSlotID: "slot-1",
      edge: .right
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))
    XCTAssertEqual(surface.mappedTabCount, beforeTabCount)
    XCTAssertEqual(surface.controller.allPaneIds.count, 2)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)

    harness.applyResult = .applied("tab-1")
    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1", "slot-2"])
    XCTAssertEqual(
      Set(harness.appliedSnapshots.last?.slotRecords.flatMap(\.contentIDs) ?? []),
      Set([PaneContentID("pane-1"), PaneContentID("pane-2")])
    )
  }

  func testRejectedSplitWithPaneRestoresStackedSourceSlot() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    _ = surface.performMoveToSlot(
      paneContentID: "pane-2",
      targetSlotID: "slot-1",
      targetIndex: nil
    )
    XCTAssertEqual(surface.controller.allPaneIds.count, 1)
    XCTAssertEqual(surface.controller.allTabIds.count, 2)

    harness.applyResult = .rejected("invalid_layout")
    let result = surface.performSplitWithPane(
      paneContentID: "pane-2",
      targetSlotID: "slot-1",
      edge: .right
    )

    XCTAssertEqual(result, .rejected("pane_operation_rejected"))

    harness.applyResult = .applied("tab-1")
    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))
    XCTAssertEqual(harness.appliedSnapshots.last?.slotRecords.map(\.id), ["slot-1"])
    XCTAssertEqual(
      Set(harness.appliedSnapshots.last?.slotRecords.first?.contentIDs ?? []),
      Set([PaneContentID("pane-1"), PaneContentID("pane-2")])
    )
    XCTAssertEqual(surface.controller.allTabIds.count, 2)
  }

  func testToggleMaximizeReturnsUnavailableForSinglePaneAndSucceedsAfterSplit() {
    let harness = BonsplitSurfaceHarness()
    let surface = harness.makeSurface()

    let singleResult = surface.performToggleMaximize(paneContentID: "pane-1")
    XCTAssertEqual(singleResult, .unavailable("single_pane_zoom_unavailable"))

    _ = surface.performSplitRight(targetPaneContentID: "pane-1")

    let splitResult = surface.performToggleMaximize(paneContentID: "pane-1")
    XCTAssertEqual(splitResult, .succeeded)
    XCTAssertTrue(surface.controller.isSplitZoomed)
  }
}

@MainActor
private final class BonsplitSurfaceHarness {
  private var nextPaneIndex = 2
  private(set) var appliedSnapshots: [WorkspaceTabLayoutState] = []
  private(set) var persistedLayoutState: WorkspaceTabLayoutState?
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var closedPaneContentIDs: [PaneContentID] = []
  private(set) var ignoredFocusCallbacks:
    [(paneID: PaneContentID?, diagnosticSlotID: PaneSlotID?)] = []
  var applyResult: ApplyBonsplitLayoutSnapshotResult
  var applyResults: [ApplyBonsplitLayoutSnapshotResult] = []
  var closeResult: PaneContentCloseResult?
  var reservedTitleOverride: String?
  private let dispatchAction:
    @MainActor @Sendable (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult

  init(
    applyResult: ApplyBonsplitLayoutSnapshotResult = .applied("tab-1"),
    dispatchAction:
      @escaping @MainActor @Sendable (
        ActionRequest, ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _ in
        .unavailable(
          ActionUnavailable(reason: "dispatch_unavailable", diagnosticCode: "dispatch_unavailable"))
      }
  ) {
    self.applyResult = applyResult
    self.dispatchAction = dispatchAction
  }

  func makeSurface(
    initialTitleOverride: String? = nil,
    layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil
  ) -> BonsplitWorkspaceTabSurface {
    let initialLayoutState = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )
    persistedLayoutState = initialLayoutState
    return BonsplitWorkspaceTabSurface(
      workspaceTabID: "tab-1",
      layoutState: initialLayoutState,
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          titleOverride: initialTitleOverride,
          fallbackTitle: "Terminal 1"
        )
      ],
      reservePane: { [self] _ in reservePane() },
      applySnapshot: { [weak self] snapshot, _ in
        guard let self else {
          return .applied("tab-1")
        }
        appliedSnapshots.append(snapshot)
        let result = nextApplyResult()
        if case .applied = result {
          persistedLayoutState = snapshot
        }
        return result
      },
      focusPaneContent: { [weak self] paneID in
        self?.focusedPaneContentIDs.append(paneID)
        return .focused(paneID)
      },
      preflightClosePaneContent: { [weak self] paneID in
        self?.closeResult ?? .closed(closedPaneContentID: paneID, selectedPaneContentID: nil)
      },
      closePaneContent: { [weak self] paneID in
        self?.closedPaneContentIDs.append(paneID)
        return self?.closeResult ?? .closed(closedPaneContentID: paneID, selectedPaneContentID: nil)
      },
      recordIgnoredFocusCallback: { [weak self] paneID, selectedSlotID in
        self?.ignoredFocusCallbacks.append((paneID: paneID, diagnosticSlotID: selectedSlotID))
      },
      dispatchAction: dispatchAction,
      layoutLifecycleRecorder: layoutLifecycleRecorder
    )
  }

  private func reservePane() -> ReservedPanePlaceholder {
    defer { nextPaneIndex += 1 }
    return ReservedPanePlaceholder(
      slotID: PaneSlotID("slot-\(nextPaneIndex)"),
      paneContent: PaneContentRecord(
        id: PaneContentID("pane-\(nextPaneIndex)"),
        displayIndex: nextPaneIndex,
        kind: .terminal,
        titleOverride: reservedTitleOverride,
        fallbackTitle: "Terminal \(nextPaneIndex)"
      )
    )
  }

  func appendPaneContent(
    to surface: BonsplitWorkspaceTabSurface,
    slotID: PaneSlotID
  ) -> PaneContentID? {
    guard let paneID = surface.paneIDMap.first(where: { $0.value == slotID })?.key else {
      return nil
    }

    let reservation = reservePane()
    guard
      let tabID = surface.controller.createTab(
        title: reservation.paneContent.effectiveTitle,
        icon: "terminal",
        inPane: paneID
      )
    else {
      return nil
    }

    surface.tabIDMap[tabID] = reservation.paneContent.id
    surface.contentByID[reservation.paneContent.id] = reservation.paneContent
    _ = surface.reconcile()
    return reservation.paneContent.id
  }

  private func nextApplyResult() -> ApplyBonsplitLayoutSnapshotResult {
    guard !applyResults.isEmpty else {
      return applyResult
    }
    return applyResults.removeFirst()
  }
}

@MainActor
private final class ActionDispatchRecorder: @unchecked Sendable {
  private(set) var requests: [ActionRequest] = []
  private(set) var confirmations: [ActionDispatchConfirmation] = []
  let result: ActionDispatchResult

  init(result: ActionDispatchResult = .succeeded(ActionDispatchReceipt(actionID: "pane.action"))) {
    self.result = result
  }

  @MainActor
  func dispatch(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    requests.append(request)
    confirmations.append(confirmation)
    return result
  }
}

private final class RecordingPaneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording {
  private(set) var events: [String] = []

  func recordSplitRight(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    let splitLabel = splitID == nil ? "nil" : "split"
    events.append(
      "split_right:\(sourceSlotID?.rawValue ?? "nil")"
        + ":\(createdSlotID.rawValue)"
        + ":\(createdPaneContentID.rawValue)"
        + ":\(splitLabel)"
    )
  }

  func recordSplitDown(
    tabID: WorkspaceTabID,
    sourceSlotID: PaneSlotID?,
    createdSlotID: PaneSlotID,
    createdPaneContentID: PaneContentID,
    splitID: String?
  ) {
    let splitLabel = splitID == nil ? "nil" : "split"
    events.append(
      "split_down:\(sourceSlotID?.rawValue ?? "nil")"
        + ":\(createdSlotID.rawValue)"
        + ":\(createdPaneContentID.rawValue)"
        + ":\(splitLabel)"
    )
  }

  func recordReconcile(tabID: WorkspaceTabID, selectedSlotID: PaneSlotID?, slotCount: Int) {
    events.append("reconcile:\(selectedSlotID?.rawValue ?? "nil"):\(slotCount)")
  }

  func recordValidationFailed(
    tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID?,
    slotCount: Int,
    reason: String
  ) {
    events.append("validation_failed:\(selectedSlotID?.rawValue ?? "nil"):\(slotCount):\(reason)")
  }
}

@MainActor
private struct BonsplitSurfaceSnapshot: Equatable {
  let mappedTabCount: Int
  let ibudoPaneCount: Int
  let controllerTabIDs: [TabID]
  let controllerPaneIDs: [PaneID]
  let tabIDMap: [TabID: PaneContentID]
  let paneIDMap: [PaneID: PaneSlotID]

  init(_ surface: BonsplitWorkspaceTabSurface) {
    mappedTabCount = surface.mappedTabCount
    ibudoPaneCount = surface.ibudoPaneCount
    controllerTabIDs = surface.controller.allTabIds
    controllerPaneIDs = surface.controller.allPaneIds
    tabIDMap = surface.tabIDMap
    paneIDMap = surface.paneIDMap
  }
}
