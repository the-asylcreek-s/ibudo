import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

@MainActor
struct PaneOperationSwiftPMTests {
  @Test func testMaximizePaneIsSessionOnlyTabState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let sourcePaneID = store.selectedTab!.focusState.selectedPaneContentID!
    guard case .created(let placeholderPaneID) = store.createLocalTerminalPane(in: tabID) else {
      Issue.record("Expected second pane")
      return
    }
    let snapshot = twoPaneSnapshot(
      selectedSlotID: "slot-1",
      secondPaneID: placeholderPaneID
    )

    _ = store.applyBonsplitLayoutSnapshot(snapshot, to: tabID)

    expectEqual(store.selectedTab!.maximizedPaneContentID, nil)
    expectEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .maximized(sourcePaneID))
    expectEqual(store.selectedTab!.maximizedPaneContentID, sourcePaneID)
    expectEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .restored)
    #expect(store.selectedTab!.maximizedPaneContentID == nil)
    expectEqual(store.selectedTab!.layoutState.root.leafSlotIDs.count, 2)
    _ = snapshot
  }

  @Test func testMaximizeFollowsFocusInsideItsSlotAndEndsWhenFocusLeavesIt() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    guard case .created(let siblingID) = store.createLocalTerminalPane(in: tabID),
      case .created(let otherSlotID) = store.createLocalTerminalPane(in: tabID)
    else {
      Issue.record("Expected three panes")
      return
    }
    var snapshot = twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: otherSlotID)
    snapshot.slotRecords[0].contentIDs = ["pane-1", siblingID]
    expectEqual(store.applyBonsplitLayoutSnapshot(snapshot, to: tabID), .applied(tabID))

    expectEqual(store.toggleMaximizedPane("pane-1", in: tabID), .maximized("pane-1"))
    store.selectPaneContent(siblingID, in: tabID)
    expectEqual(store.selectedTab!.maximizedPaneContentID, siblingID)
    expectEqual(store.toggleMaximizedPane("pane-1", in: tabID), .restored)

    expectEqual(store.toggleMaximizedPane(siblingID, in: tabID), .maximized(siblingID))
    store.selectPaneContent(otherSlotID, in: tabID)
    #expect(store.selectedTab!.maximizedPaneContentID == nil)
    #expect(store.selectedTab!.isPaneVisible(otherSlotID))
  }

  @Test func testReorderInSlotPreservesPaneIdentityAndSelection() {
    let slot = PaneSlotRecord(
      id: "slot-1",
      contentIDs: ["pane-1", "pane-2", "pane-3"],
      selectedContentID: "pane-2",
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )

    var mutatedSlot = slot
    let result = mutatedSlot.reorderContent(
      "pane-2", toIndex: 0, now: Date(timeIntervalSince1970: 2))

    expectEqual(result, .reordered(paneContentID: "pane-2", targetIndex: 0))
    expectEqual(mutatedSlot.contentIDs, ["pane-2", "pane-1", "pane-3"])
    expectEqual(mutatedSlot.selectedContentID, "pane-2")
  }
}

private func twoPaneSnapshot(
  selectedSlotID: PaneSlotID,
  secondPaneID: PaneContentID
) -> WorkspaceTabLayoutState {
  WorkspaceTabLayoutState(
    root: .split(
      SerializedSplitLayoutBranch(
        id: "split-1",
        axis: .horizontal,
        ratio: 0.5,
        first: .leaf(slotID: "slot-1"),
        second: .leaf(slotID: "slot-2")
      )
    ),
    selectedSlotID: selectedSlotID,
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
        contentIDs: [secondPaneID],
        selectedContentID: secondPaneID,
        createdAt: Date(timeIntervalSince1970: 2),
        updatedAt: Date(timeIntervalSince1970: 2)
      ),
    ]
  )
}
