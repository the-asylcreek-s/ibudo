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
    let preCloseSlotIDTab2 = store.tabs.first { $0.id == "tab-2" }!.layoutState.rootSlotID
    let preClosePaneIDTab3 = store.tabs.first { $0.id == "tab-3" }!.paneContents[0].id
    let preCloseSlotIDTab3 = store.tabs.first { $0.id == "tab-3" }!.layoutState.rootSlotID

    XCTAssertEqual(store.closeTab("tab-2"), .closed(selectedTabID: "tab-3"))
    let createResult = store.createTab()

    XCTAssertEqual(createResult, .created("tab-4"))
    let newTab = store.tabs.first { $0.id == "tab-4" }!
    let newPaneID = newTab.paneContents[0].id
    let newSlotID = newTab.layoutState.rootSlotID

    XCTAssertEqual(store.tabs.map(\.displayIndex), [1, 2, 3])
    XCTAssertEqual(store.tabs.map(\.effectiveTitle), ["Tab 1", "Tab 2", "Tab 3"])
    XCTAssertNotEqual(newPaneID, preClosePaneIDTab2)
    XCTAssertNotEqual(newPaneID, preClosePaneIDTab3)
    XCTAssertNotEqual(newSlotID, preCloseSlotIDTab2)
    XCTAssertNotEqual(newSlotID, preCloseSlotIDTab3)

    let paneIDs = Set(store.tabs.flatMap { $0.paneContents.map { $0.id.rawValue } })
    let slotIDs = Set(store.tabs.map { $0.layoutState.rootSlotID.rawValue })
    XCTAssertEqual(paneIDs.count, store.tabs.count)
    XCTAssertEqual(slotIDs.count, store.tabs.count)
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
