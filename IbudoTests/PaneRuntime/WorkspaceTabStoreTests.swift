import IbudoCore
import IbudoPaneRuntime
import XCTest

@MainActor
final class WorkspaceTabStoreTests: XCTestCase {
  func testDefaultStoreCreatesOneSelectedWorkspaceTab() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.tabs.count, 1)
    XCTAssertEqual(store.selectedTabID, store.tabs[0].id)
    XCTAssertEqual(store.tabs[0].displayIndex, 1)
    XCTAssertEqual(store.tabs[0].effectiveTitle, "Tab 1")
    XCTAssertEqual(store.tabs[0].paneContents.count, 1)
    XCTAssertEqual(store.tabs[0].paneContents[0].kind, .terminal)
  }

  func testCreateTabAllocatesStableIDAndSelectsNewTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let result = store.createTab()

    XCTAssertEqual(result, .created(WorkspaceTabID("tab-2")))
    XCTAssertEqual(store.tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testPaneContentIndexesAreScopedToWorkspaceTabs() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    _ = store.createTab()
    let secondTabPlaceholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      WorkspaceTabLayoutState(
        root: .split(
          SerializedSplitLayoutBranch(
            id: "split-1",
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(slotID: "slot-2"),
            second: .leaf(slotID: secondTabPlaceholder.slotID)
          )
        ),
        selectedSlotID: secondTabPlaceholder.slotID,
        slotRecords: [
          PaneSlotRecord(
            id: "slot-2",
            contentIDs: ["pane-2"],
            selectedContentID: "pane-2",
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
          ),
          PaneSlotRecord(
            id: secondTabPlaceholder.slotID,
            contentIDs: [secondTabPlaceholder.paneContent.id],
            selectedContentID: secondTabPlaceholder.paneContent.id,
            createdAt: Date(timeIntervalSince1970: 2),
            updatedAt: Date(timeIntervalSince1970: 2)
          ),
        ]
      ),
      appendingPaneContent: secondTabPlaceholder.paneContent
    )
    _ = store.selectTab("tab-1")
    let firstTabPlaceholder = store.reservePlaceholderPaneIdentity()

    XCTAssertEqual(store.tabs[0].paneContents[0].displayIndex, 1)
    XCTAssertEqual(store.tabs[0].paneContents[0].effectiveTitle, "Terminal 1")
    XCTAssertEqual(store.tabs[1].paneContents.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.effectiveTitle), ["Terminal 1", "Terminal 2"])
    XCTAssertEqual(firstTabPlaceholder.paneContent.id, "pane-4")
    XCTAssertEqual(firstTabPlaceholder.paneContent.displayIndex, 2)
    XCTAssertEqual(firstTabPlaceholder.paneContent.effectiveTitle, "Terminal 2")
  }

  func testSelectTabRestoresIndependentSidebarState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    store.updateSidebarMode(.git, for: "tab-2")
    _ = store.selectTab("tab-1")

    XCTAssertEqual(store.selectedTab?.sidebarState.activeMode, .files)

    _ = store.selectTab("tab-2")

    XCTAssertEqual(store.selectedTab?.sidebarState.activeMode, .git)
  }

  func testSelectUnknownTabKeepsCurrentSelection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    XCTAssertEqual(store.selectTab("missing-tab"), .notFound("missing-tab"))
    XCTAssertEqual(store.selectedTabID, "tab-1")
  }

  func testRenameRejectsEmptyTitles() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.renameTab(store.selectedTabID, title: "   "), .invalidTitle)
    XCTAssertEqual(store.selectedTab?.effectiveTitle, "Tab 1")
  }

  func testRenameTrimsValidTitles() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    XCTAssertEqual(store.renameTab("tab-1", title: "  API  "), .renamed("tab-1"))
    XCTAssertEqual(store.selectedTab?.effectiveTitle, "API")
  }

  func testWorkspaceTabMutationsEmitTraceEventsWhenRecorderExists() {
    let recorder = RecordingWorkspaceTabLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      lifecycleRecorder: recorder
    )

    _ = store.createTab()
    _ = store.renameTab("tab-2", title: "API")
    _ = store.selectTab("tab-1")
    _ = store.closeTab("tab-2")

    XCTAssertEqual(
      recorder.eventNames,
      ["create", "rename", "select", "close"]
    )
    XCTAssertEqual(
      recorder.tabIDs,
      ["tab-2", "tab-2", "tab-1", "tab-2"]
    )
  }

  func testCloseSelectedTabSelectsNearestSurvivor() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    XCTAssertEqual(store.selectedTabID, "tab-3")
    XCTAssertEqual(store.closeTab("tab-3"), .closed(selectedTabID: "tab-2"))
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testCloseTabReindexesSurvivors() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    XCTAssertEqual(store.closeTab("tab-2"), .closed(selectedTabID: "tab-3"))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1", "tab-3"])
    XCTAssertEqual(store.tabs.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.tabs.map(\.effectiveTitle), ["Tab 1", "Tab 2"])
  }

  func testCreateAfterClosingMiddleTabUsesUniquePaneAndSlotIdentities() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    let preClosePaneIDTab2 = store.tabs.first { $0.id == "tab-2" }!.paneContents[0].id
    let preCloseSlotIDTab2 = store.tabs.first { $0.id == "tab-2" }!.layoutState.root.leafSlotID
    let preClosePaneIDTab3 = store.tabs.first { $0.id == "tab-3" }!.paneContents[0].id
    let preCloseSlotIDTab3 = store.tabs.first { $0.id == "tab-3" }!.layoutState.root.leafSlotID

    XCTAssertEqual(store.closeTab("tab-2"), .closed(selectedTabID: "tab-3"))
    let createResult = store.createTab()

    XCTAssertEqual(createResult, .created("tab-4"))
    let newTab = store.tabs.first { $0.id == "tab-4" }!
    let newPaneID = newTab.paneContents[0].id
    let newSlotID = newTab.layoutState.root.leafSlotID

    XCTAssertEqual(store.tabs.map(\.displayIndex), [1, 2, 3])
    XCTAssertEqual(store.tabs.map(\.effectiveTitle), ["Tab 1", "Tab 2", "Tab 3"])
    XCTAssertNotEqual(newPaneID, preClosePaneIDTab2)
    XCTAssertNotEqual(newPaneID, preClosePaneIDTab3)
    XCTAssertNotEqual(newSlotID, preCloseSlotIDTab2)
    XCTAssertNotEqual(newSlotID, preCloseSlotIDTab3)

    let paneIDs = Set(store.tabs.flatMap { $0.paneContents.map { $0.id.rawValue } })
    let slotIDs = Set(store.tabs.compactMap { $0.layoutState.root.leafSlotID?.rawValue })
    XCTAssertEqual(paneIDs.count, store.tabs.count)
    XCTAssertEqual(slotIDs.count, store.tabs.count)
  }

  func testReservePlaceholderPaneIdentityUsesNextPaneAndSlotIndexes() {
    let store = WorkspaceTabStore()

    let placeholder = store.reservePlaceholderPaneIdentity()

    XCTAssertEqual(placeholder.slotID, "slot-2")
    XCTAssertEqual(placeholder.paneContent.id, "pane-2")
    XCTAssertEqual(placeholder.paneContent.displayIndex, 2)
    XCTAssertEqual(placeholder.paneContent.kind, .terminal)
  }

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

  func testCloseLastTabIsRejected() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.closeTab(store.selectedTabID), .lastTabRejected)
    XCTAssertEqual(store.tabs.count, 1)
  }
}

private final class RecordingWorkspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording {
  private(set) var events: [(name: String, tabID: WorkspaceTabID)] = []

  func recordCreate(tabID: WorkspaceTabID) {
    events.append((name: "create", tabID: tabID))
  }

  func recordSelect(tabID: WorkspaceTabID) {
    events.append((name: "select", tabID: tabID))
  }

  func recordRename(tabID: WorkspaceTabID) {
    events.append((name: "rename", tabID: tabID))
  }

  func recordClose(tabID: WorkspaceTabID) {
    events.append((name: "close", tabID: tabID))
  }

  var eventNames: [String] {
    events.map(\.name)
  }

  var tabIDs: [String] {
    events.map { $0.tabID.rawValue }
  }
}
