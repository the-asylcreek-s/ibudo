import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

@MainActor
struct PaneOperationSwiftPMTests {
  @Test func testRenamePaneStoresTrimmedTitleOverride() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.selectedPaneContentID!

    let result = store.renamePaneContent(paneID, in: tabID, title: "  server  ")

    expectEqual(result, .renamed(paneID))
    let pane = store.tabs.first { $0.id == tabID }!.paneContents.first { $0.id == paneID }!
    expectEqual(pane.titleOverride, "server")
    expectEqual(pane.effectiveTitle, "server")
  }

  @Test func testRenamePaneRejectsEmptyTitle() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.selectedPaneContentID!

    let result = store.renamePaneContent(paneID, in: tabID, title: "   ")

    expectEqual(result, .invalidTitle)
    let pane = store.tabs.first { $0.id == tabID }!.paneContents.first { $0.id == paneID }!
    #expect(pane.titleOverride == nil)
  }

  @Test func testClearPaneTitleRemovesOnlyOverride() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.selectedPaneContentID!
    _ = store.renamePaneContent(paneID, in: tabID, title: "server")

    let result = store.clearPaneContentTitle(paneID, in: tabID)

    expectEqual(result, .cleared(paneID))
    let pane = store.tabs.first { $0.id == tabID }!.paneContents.first { $0.id == paneID }!
    #expect(pane.titleOverride == nil)
    expectEqual(pane.effectiveTitle, "Terminal 1")
  }

  @Test func testMaximizePaneIsSessionOnlyTabState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let sourcePaneID = store.selectedTab!.focusState.selectedPaneContentID!
    let placeholderPaneID: PaneContentID = "pane-2"
    let snapshot = twoPaneSnapshot(
      selectedSlotID: "slot-1",
      secondPaneID: placeholderPaneID
    )
    let appendingPane = PaneContentRecord(
      id: placeholderPaneID,
      displayIndex: 2,
      kind: .terminal,
      titleOverride: nil,
      fallbackTitle: "Terminal 2"
    )

    _ = store.applyBonsplitLayoutSnapshot(snapshot, to: tabID, appendingPaneContent: appendingPane)

    expectEqual(store.selectedTab!.maximizedPaneContentID, nil)
    expectEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .maximized(sourcePaneID))
    expectEqual(store.selectedTab!.maximizedPaneContentID, sourcePaneID)
    expectEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .restored)
    #expect(store.selectedTab!.maximizedPaneContentID == nil)
    expectEqual(store.selectedTab!.layoutState.root.leafSlotIDs.count, 2)
    _ = snapshot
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
