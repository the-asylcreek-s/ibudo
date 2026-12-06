import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func testApplyBonsplitLayoutSnapshotRejectsContentMismatchAndAllowsRatioChange() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    let splitSnapshot = twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: secondPaneID)
    expectEqual(store.applyBonsplitLayoutSnapshot(splitSnapshot), .applied("tab-1"))
    let beforeTab = store.selectedTab!

    let fewerSnapshot = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 3)
    )
    expectEqual(
      store.applyBonsplitLayoutSnapshot(fewerSnapshot, now: Date(timeIntervalSince1970: 4)),
      .rejected("layout_content_mismatch")
    )
    expectEqual(store.selectedTab, beforeTab)

    let moreSnapshot = WorkspaceTabLayoutState(
      root: splitSnapshot.root,
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1", "pane-extra"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 4)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: [secondPaneID],
          selectedContentID: secondPaneID,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 4)
        ),
      ]
    )
    expectEqual(
      store.applyBonsplitLayoutSnapshot(moreSnapshot, now: Date(timeIntervalSince1970: 5)),
      .rejected("layout_content_mismatch")
    )
    expectEqual(store.selectedTab, beforeTab)

    let ratioSnapshot = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.35,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: splitSnapshot.slotRecords
    )
    expectEqual(
      store.applyBonsplitLayoutSnapshot(ratioSnapshot, now: Date(timeIntervalSince1970: 6)),
      .applied("tab-1")
    )
    expectEqual(store.selectedTab?.layoutState, ratioSnapshot)
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", secondPaneID])
  }

  @Test func testApplyBonsplitLayoutSnapshotAdoptsSnapshotSelectedPaneFocus() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let result = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-2", secondPaneID: secondPaneID),
      now: Date(timeIntervalSince1970: 3)
    )

    expectEqual(result, .applied("tab-1"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, secondPaneID)
    expectEqual(
      store.selectedTab?.focusState.focusHistory, [secondPaneID, "pane-1"])
    expectEqual(
      store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, secondPaneID
    )
    assertSelectedLayoutFocus(
      store.selectedTab, paneID: secondPaneID, slotID: "slot-2")
  }

  @Test func testApplyBonsplitLayoutSnapshotRecordsFocusWhenSnapshotChangesFocus() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.focusPaneContent("pane-1", in: "tab-1")
    recorder.reset()

    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-2", secondPaneID: secondPaneID),
      now: Date(timeIntervalSince1970: 3)
    )

    expectEqual(recorder.events, [.focused("pane-2", Date(timeIntervalSince1970: 3))])
  }

  @Test func testApplyBonsplitLayoutSnapshotDoesNotRecordFocusWhenFocusIsUnchanged() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )

    _ = store.applyBonsplitLayoutSnapshot(
      .initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: Date(timeIntervalSince1970: 4)
      ),
      now: Date(timeIntervalSince1970: 5)
    )

    expectEqual(recorder.events, [])
  }

  @Test func testInvalidBonsplitLayoutSnapshotIsRejectedAndLeavesStateUnchanged() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let originalTab = store.selectedTab!
    let snapshot = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-1")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: originalTab.layoutState.slotRecords
    )

    let result = store.applyBonsplitLayoutSnapshot(
      snapshot,
      now: Date(timeIntervalSince1970: 3)
    )

    expectEqual(result, .rejected("duplicate_slot_ids"))
    expectEqual(store.selectedTab, originalTab)
  }

  @Test func testApplyBonsplitLayoutSnapshotCanTargetNonSelectedTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let snapshot = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )

    let result = store.applyBonsplitLayoutSnapshot(
      snapshot,
      to: "tab-1",
      now: Date(timeIntervalSince1970: 3)
    )

    expectEqual(result, .applied("tab-1"))
    expectEqual(store.selectedTabID, "tab-2")
    expectEqual(store.tabs.first { $0.id == "tab-1" }?.updatedAt, Date(timeIntervalSince1970: 3))
  }

  @Test func testApplyBonsplitLayoutSnapshotReportsMissingSelectedTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let snapshot = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )

    let result = store.applyBonsplitLayoutSnapshot(snapshot, to: "missing-tab")

    expectEqual(result, .tabNotFound("missing-tab"))
  }

  @Test func testApplyBonsplitLayoutSnapshotWithoutSelectedContentKeepsLayoutSyncedToFocus() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      now: Date(timeIntervalSince1970: 1)
    )
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.focusPaneContent("pane-1", in: "tab-1")
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshotWithoutSelectedContent(
        selectedSlotID: "slot-2",
        secondPaneID: secondPaneID
      ),
      now: Date(timeIntervalSince1970: 2)
    )

    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    assertSelectedLayoutFocus(store.selectedTab, paneID: "pane-1", slotID: "slot-1")
    expectEqual(store.selectedTab?.updatedAt, Date(timeIntervalSince1970: 2))
  }
}
