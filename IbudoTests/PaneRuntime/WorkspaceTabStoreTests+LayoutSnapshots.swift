import IbudoCore
import IbudoPaneRuntime
import XCTest

extension WorkspaceTabStoreTests {
  func testApplyBonsplitLayoutSnapshotUpdatesSelectedTabAndAppendsPaneContent() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    let snapshot = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-2",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: ["pane-2"],
          selectedContentID: "pane-2",
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )

    let result = store.applyBonsplitLayoutSnapshot(
      snapshot,
      appendingPaneContent: placeholder.paneContent,
      now: Date(timeIntervalSince1970: 3)
    )

    XCTAssertEqual(result, .applied(store.selectedTabID))
    XCTAssertEqual(store.selectedTab?.layoutState, snapshot)
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
    XCTAssertEqual(store.selectedTab?.updatedAt, Date(timeIntervalSince1970: 3))
  }

  func testApplyBonsplitLayoutSnapshotAdoptsSnapshotSelectedPaneFocus() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()

    let result = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent,
      now: Date(timeIntervalSince1970: 3)
    )

    XCTAssertEqual(result, .applied("tab-1"))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, placeholder.paneContent.id)
    XCTAssertEqual(
      store.selectedTab?.focusState.focusHistory, [placeholder.paneContent.id, "pane-1"])
    XCTAssertEqual(
      store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, placeholder.paneContent.id
    )
    assertSelectedLayoutFocus(
      store.selectedTab, paneID: placeholder.paneContent.id, slotID: placeholder.slotID)
  }

  func testApplyBonsplitLayoutSnapshotPrunesContentAbsentFromAcceptedSnapshot() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent,
      now: Date(timeIntervalSince1970: 4)
    )

    let shrinkResult = store.applyBonsplitLayoutSnapshot(
      .initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: Date(timeIntervalSince1970: 4)
      ),
      now: Date(timeIntervalSince1970: 5)
    )

    XCTAssertEqual(shrinkResult, .applied("tab-1"))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.flatMap(\.contentIDs), ["pane-1"])
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.focusState.focusHistory, ["pane-1"])
    XCTAssertEqual(
      recorder.events,
      [
        .focused("pane-2", Date(timeIntervalSince1970: 4)),
        .focused("pane-1", Date(timeIntervalSince1970: 5)),
      ]
    )
  }

  func testApplyBonsplitLayoutSnapshotRecordsFocusWhenSnapshotChangesFocus() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let placeholder = store.reservePlaceholderPaneIdentity()

    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent,
      now: Date(timeIntervalSince1970: 3)
    )

    XCTAssertEqual(recorder.events, [.focused("pane-2", Date(timeIntervalSince1970: 3))])
  }

  func testApplyBonsplitLayoutSnapshotDoesNotRecordFocusWhenFocusIsUnchanged() {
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

    XCTAssertEqual(recorder.events, [])
  }

  func testInvalidBonsplitLayoutSnapshotIsRejectedAndLeavesStateUnchanged() {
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

    XCTAssertEqual(result, .rejected("duplicate_slot_ids"))
    XCTAssertEqual(store.selectedTab, originalTab)
  }

  func testApplyBonsplitLayoutSnapshotCanTargetNonSelectedTab() {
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

    XCTAssertEqual(result, .applied("tab-1"))
    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(store.tabs.first { $0.id == "tab-1" }?.updatedAt, Date(timeIntervalSince1970: 3))
  }

  func testApplyBonsplitLayoutSnapshotReportsMissingSelectedTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let snapshot = WorkspaceTabLayoutState.initial(
      slotID: "slot-1",
      paneContentID: "pane-1",
      now: Date(timeIntervalSince1970: 1)
    )

    let result = store.applyBonsplitLayoutSnapshot(snapshot, to: "missing-tab")

    XCTAssertEqual(result, .tabNotFound("missing-tab"))
  }

  func testApplyBonsplitLayoutSnapshotWithoutSelectedContentKeepsLayoutSyncedToFocus() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      now: Date(timeIntervalSince1970: 1)
    )
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshotWithoutSelectedContent(
        selectedSlotID: placeholder.slotID,
        secondPaneID: placeholder.paneContent.id
      ),
      appendingPaneContent: placeholder.paneContent,
      now: Date(timeIntervalSince1970: 2)
    )

    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    assertSelectedLayoutFocus(store.selectedTab, paneID: "pane-1", slotID: "slot-1")
    XCTAssertEqual(store.selectedTab?.updatedAt, Date(timeIntervalSince1970: 2))
  }

  func testSnapshotPruneMaximizedPaneClearsMaximizedState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    XCTAssertEqual(store.toggleMaximizedPane("pane-2", in: "tab-1"), .maximized("pane-2"))
    XCTAssertEqual(store.selectedTab?.maximizedPaneContentID, "pane-2")

    let result = store.applyBonsplitLayoutSnapshot(
      .initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: Date(timeIntervalSince1970: 3)
      )
    )

    XCTAssertEqual(result, .applied("tab-1"))
    XCTAssertNil(store.selectedTab?.maximizedPaneContentID)
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
  }
}
