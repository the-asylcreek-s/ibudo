import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import Foundation
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func activitySharesSidebarTransitionsAndTabOwnership() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    store.toggleSidebarMode(.files, for: "tab-1")
    for visible in [true, false, true, false] {
      store.toggleSidebarMode(.activity, for: "tab-1")
      expectEqual(store.selectedTab?.sidebarState.activeMode, .activity)
      expectEqual(store.selectedTab?.sidebarState.isVisible, visible)
    }
    store.showSidebarMode(.activity, for: "tab-1")
    expectEqual(store.showSidebarMode(.activity, for: "tab-1"), false)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)
    _ = store.createTab()
    expectEqual(store.selectedTab?.sidebarState.isVisible, false)
    store.toggleSidebarMode(.files, for: "tab-2")
    _ = store.selectTab("tab-1")
    expectEqual(store.selectedTab?.sidebarState.activeMode, .activity)
    store.toggleSidebarMode(.files, for: "tab-1")
    expectEqual(store.selectedTab?.sidebarState.activeMode, .files)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)
  }

  @Test func testDefaultStoreCreatesOneSelectedWorkspaceTab() {
    let store = WorkspaceTabStore()

    expectEqual(store.tabs.count, 1)
    expectEqual(store.selectedTabID, store.tabs[0].id)
    expectEqual(store.tabs[0].displayIndex, 1)
    expectEqual(store.tabs[0].effectiveTitle, "Tab 1")
    expectEqual(store.tabs[0].paneContents.count, 1)
    expectEqual(store.tabs[0].paneContents[0].kind, .terminal)
    expectEqual(store.tabs[0].sidebarState.isVisible, false)
  }

  @Test func testCreateTabAllocatesStableIDAndSelectsNewTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let result = store.createTab()

    expectEqual(result, .created(WorkspaceTabID("tab-2")))
    expectEqual(store.tabs.map(\.displayIndex), [1, 2])
    expectEqual(store.selectedTabID, "tab-2")
  }

  @Test func testPaneContentIndexesAreScopedToWorkspaceTabs() {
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

    expectEqual(store.tabs[0].paneContents[0].displayIndex, 1)
    expectEqual(store.tabs[0].paneContents[0].effectiveTitle, "Terminal 1")
    expectEqual(store.tabs[1].paneContents.map(\.displayIndex), [1, 2])
    expectEqual(store.tabs[1].paneContents.map(\.effectiveTitle), ["Terminal 1", "Terminal 2"])
    expectEqual(firstTabPlaceholder.paneContent.id, "pane-4")
    expectEqual(firstTabPlaceholder.paneContent.displayIndex, 2)
    expectEqual(firstTabPlaceholder.paneContent.effectiveTitle, "Terminal 2")
  }

  @Test func testSelectTabRestoresIndependentSidebarState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    store.updateSidebarMode(.git, for: "tab-2")
    _ = store.selectTab("tab-1")

    expectEqual(store.selectedTab?.sidebarState.activeMode, .files)

    _ = store.selectTab("tab-2")

    expectEqual(store.selectedTab?.sidebarState.activeMode, .git)
  }

  @Test func testToggleSidebarModeOpensHiddenSnippetsSidebar() {
    let tab = restoredTab(sidebarState: RightSidebarTabState(activeMode: .git, isVisible: false))
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1")

    store.toggleSidebarMode(.snippets, for: "tab-1")

    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)
  }

  @Test func testToggleSidebarModeSwitchesVisibleSidebarToSnippets() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    store.updateSidebarMode(.git, for: "tab-1")

    store.toggleSidebarMode(.snippets, for: "tab-1")

    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)
  }

  @Test func testToggleSidebarModeHidesVisibleActiveSnippetsSidebar() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    store.toggleSidebarMode(.snippets, for: "tab-1")
    store.toggleSidebarMode(.snippets, for: "tab-1")

    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, false)
  }

  @Test func testShowSidebarModeOpensHiddenSnippetsSidebarWithoutToggleSemantics() {
    let tab = restoredTab(sidebarState: RightSidebarTabState(activeMode: .git, isVisible: false))
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1")

    expectEqual(store.showSidebarMode(.snippets, for: "tab-1"), true)
    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)

    expectEqual(store.showSidebarMode(.snippets, for: "tab-1"), false)
    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)
  }

  @Test func testToggleSidebarModeMutatesOnlyRequestedTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.selectTab("tab-1")

    store.toggleSidebarMode(.snippets, for: "tab-1")

    expectEqual(store.tabs.first { $0.id == "tab-1" }?.sidebarState.activeMode, .snippets)
    expectEqual(store.tabs.first { $0.id == "tab-1" }?.sidebarState.isVisible, true)
    expectEqual(store.tabs.first { $0.id == "tab-2" }?.sidebarState.activeMode, .files)
    expectEqual(store.tabs.first { $0.id == "tab-2" }?.sidebarState.isVisible, false)
  }

  @Test func testRestoredHiddenSidebarStaysHiddenUntilToggled() {
    let now = Date(timeIntervalSince1970: 1)
    let tab = restoredTab(sidebarState: RightSidebarTabState(activeMode: .snippets, isVisible: false))
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1", now: now)

    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, false)

    store.toggleSidebarMode(.snippets, for: "tab-1")

    expectEqual(store.selectedTab?.sidebarState.activeMode, .snippets)
    expectEqual(store.selectedTab?.sidebarState.isVisible, true)
  }

  @Test func testSelectUnknownTabKeepsCurrentSelection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    expectEqual(store.selectTab("missing-tab"), .notFound("missing-tab"))
    expectEqual(store.selectedTabID, "tab-1")
  }

  @Test func testRenameRejectsEmptyTitles() {
    let store = WorkspaceTabStore()

    expectEqual(store.renameTab(store.selectedTabID, title: "   "), .invalidTitle)
    expectEqual(store.selectedTab?.effectiveTitle, "Tab 1")
  }

  @Test func testRenameTrimsValidTitles() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    expectEqual(store.renameTab("tab-1", title: "  API  "), .renamed("tab-1"))
    expectEqual(store.selectedTab?.effectiveTitle, "API")
  }

  @Test func testWorkspaceTabMutationsEmitTraceEventsWhenRecorderExists() {
    let recorder = RecordingWorkspaceTabLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      lifecycleRecorder: recorder
    )

    _ = store.createTab()
    _ = store.renameTab("tab-2", title: "API")
    _ = store.selectTab("tab-1")
    _ = store.closeTab("tab-2")

    expectEqual(
      recorder.eventNames,
      ["create", "rename", "select", "close"]
    )
    expectEqual(
      recorder.tabIDs,
      ["tab-2", "tab-2", "tab-1", "tab-2"]
    )
  }

  @Test func testCloseSelectedTabSelectsNearestSurvivor() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    expectEqual(store.selectedTabID, "tab-3")
    expectEqual(store.closeTab("tab-3"), .closed(selectedTabID: "tab-2"))
    expectEqual(store.selectedTabID, "tab-2")
  }

  @Test func testCloseTabReindexesSurvivors() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    expectEqual(store.closeTab("tab-2"), .closed(selectedTabID: "tab-3"))
    expectEqual(store.tabs.map(\.id), ["tab-1", "tab-3"])
    expectEqual(store.tabs.map(\.displayIndex), [1, 2])
    expectEqual(store.tabs.map(\.effectiveTitle), ["Tab 1", "Tab 2"])
  }

  @Test func testCreateAfterClosingMiddleTabUsesUniquePaneAndSlotIdentities() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()

    let preClosePaneIDTab2 = store.tabs.first { $0.id == "tab-2" }!.paneContents[0].id
    let preCloseSlotIDTab2 = store.tabs.first { $0.id == "tab-2" }!.layoutState.root.leafSlotID
    let preClosePaneIDTab3 = store.tabs.first { $0.id == "tab-3" }!.paneContents[0].id
    let preCloseSlotIDTab3 = store.tabs.first { $0.id == "tab-3" }!.layoutState.root.leafSlotID

    expectEqual(store.closeTab("tab-2"), .closed(selectedTabID: "tab-3"))
    let createResult = store.createTab()

    expectEqual(createResult, .created("tab-4"))
    let newTab = store.tabs.first { $0.id == "tab-4" }!
    let newPaneID = newTab.paneContents[0].id
    let newSlotID = newTab.layoutState.root.leafSlotID

    expectEqual(store.tabs.map(\.displayIndex), [1, 2, 3])
    expectEqual(store.tabs.map(\.effectiveTitle), ["Tab 1", "Tab 2", "Tab 3"])
    expectNotEqual(newPaneID, preClosePaneIDTab2)
    expectNotEqual(newPaneID, preClosePaneIDTab3)
    expectNotEqual(newSlotID, preCloseSlotIDTab2)
    expectNotEqual(newSlotID, preCloseSlotIDTab3)

    let paneIDs = Set(store.tabs.flatMap { $0.paneContents.map { $0.id.rawValue } })
    let slotIDs = Set(store.tabs.compactMap { $0.layoutState.root.leafSlotID?.rawValue })
    expectEqual(paneIDs.count, store.tabs.count)
    expectEqual(slotIDs.count, store.tabs.count)
  }

  @Test func testReservePlaceholderPaneIdentityUsesNextPaneAndSlotIndexes() {
    let store = WorkspaceTabStore()

    let placeholder = store.reservePlaceholderPaneIdentity()

    expectEqual(placeholder.slotID, "slot-2")
    expectEqual(placeholder.paneContent.id, "pane-2")
    expectEqual(placeholder.paneContent.displayIndex, 2)
    expectEqual(placeholder.paneContent.kind, .terminal)
  }

  @Test func testCloseLastTabIsRejected() {
    let store = WorkspaceTabStore()

    expectEqual(store.closeTab(store.selectedTabID), .lastTabRejected)
    expectEqual(store.tabs.count, 1)
  }

  @Test func testCloseUnknownTabReportsNotFoundBeforeLastTabRejection() {
    let store = WorkspaceTabStore()
    let initialSelectedTabID = store.selectedTabID

    expectEqual(store.closeTab("missing-tab"), .notFound("missing-tab"))
    expectEqual(store.tabs.count, 1)
    expectEqual(store.selectedTabID, initialSelectedTabID)
  }

  @Test func testCloseTabsForWorkspaceDeletionUsesPaneAndTabCloseLifecycle() {
    let tabRecorder = RecordingWorkspaceTabLifecycleRecorder()
    let paneRecorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      lifecycleRecorder: tabRecorder,
      paneLifecycleRecorder: paneRecorder
    )
    let browserPane = PaneContentRecord(
      id: "pane-browser",
      displayIndex: 2,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    _ = store.applyBonsplitLayoutSnapshot(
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
            contentIDs: ["pane-browser"],
            selectedContentID: "pane-browser",
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
          ),
        ]
      ),
      appendingPaneContent: browserPane
    )
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    store.closeTabsForWorkspaceDeletion(now: Date(timeIntervalSince1970: 2))

    expectEqual(store.tabs, [])
    expectEqual(tabRecorder.eventNames, ["close"])
    expectEqual(tabRecorder.tabIDs, ["tab-1"])
    expectEqual(
      Array(paneRecorder.events.suffix(3)),
      [
        .focused("pane-browser", Date(timeIntervalSince1970: 2)),
        .closed("pane-1", Date(timeIntervalSince1970: 2)),
        .closed("pane-browser", Date(timeIntervalSince1970: 2)),
      ]
    )
    expectEqual(Array(paneRecorder.contexts.suffix(2)).map(\.paneKind), [.terminal, .browser])
  }

  private func restoredTab(
    sidebarState: RightSidebarTabState,
    now: Date = Date(timeIntervalSince1970: 1)
  ) -> WorkspaceTabRecord {
    WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "pane-1", now: now),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
          fallbackTitle: "Terminal 1"
        )
      ],
      sidebarState: sidebarState,
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-1",
        lastFocusedTerminalLikePaneContentID: "pane-1",
        focusHistory: ["pane-1"]
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
