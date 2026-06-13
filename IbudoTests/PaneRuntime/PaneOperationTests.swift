import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class PaneOperationTests: XCTestCase {
  func testRenamePaneStoresTrimmedTitleOverride() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.focusedPaneContentID!

    let result = store.renamePaneContent(paneID, in: tabID, title: "  server  ")

    XCTAssertEqual(result, .renamed(paneID))
    let pane = store.tabs.first { $0.id == tabID }!.paneContents.first { $0.id == paneID }!
    XCTAssertEqual(pane.titleOverride, "server")
    XCTAssertEqual(pane.effectiveTitle, "server")
  }

  func testRenamePaneRejectsEmptyTitle() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.focusedPaneContentID!

    let result = store.renamePaneContent(paneID, in: tabID, title: "   ")

    XCTAssertEqual(result, .invalidTitle)
    let pane = store.tabs.first { $0.id == tabID }!.paneContents.first { $0.id == paneID }!
    XCTAssertNil(pane.titleOverride)
  }

  func testClearPaneTitleRemovesOnlyOverride() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let paneID = store.selectedTab!.focusState.focusedPaneContentID!
    _ = store.renamePaneContent(paneID, in: tabID, title: "server")

    let result = store.clearPaneContentTitle(paneID, in: tabID)

    XCTAssertEqual(result, .cleared(paneID))
    let pane = store.tabs.first { $0.id == tabID }!.paneContents.first { $0.id == paneID }!
    XCTAssertNil(pane.titleOverride)
    XCTAssertEqual(pane.effectiveTitle, "Terminal 1")
  }

  func testMaximizePaneIsSessionOnlyTabState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let tabID = store.selectedTabID
    let sourcePaneID = store.selectedTab!.focusState.focusedPaneContentID!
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

    XCTAssertEqual(store.selectedTab!.maximizedPaneContentID, nil)
    XCTAssertEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .maximized(sourcePaneID))
    XCTAssertEqual(store.selectedTab!.maximizedPaneContentID, sourcePaneID)
    XCTAssertEqual(store.toggleMaximizedPane(sourcePaneID, in: tabID), .restored)
    XCTAssertNil(store.selectedTab!.maximizedPaneContentID)
    XCTAssertEqual(store.selectedTab!.layoutState.root.leafSlotIDs.count, 2)
    _ = snapshot
  }

  func testReorderInSlotPreservesPaneIdentityAndSelection() {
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

    XCTAssertEqual(result, .reordered(paneContentID: "pane-2", targetIndex: 0))
    XCTAssertEqual(mutatedSlot.contentIDs, ["pane-2", "pane-1", "pane-3"])
    XCTAssertEqual(mutatedSlot.selectedContentID, "pane-2")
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
