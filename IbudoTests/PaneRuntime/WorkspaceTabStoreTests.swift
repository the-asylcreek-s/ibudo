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

  func testPaneFocusAndCloseEmitLifecycleRecorderEvents() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    _ = store.focusPaneContent("pane-2", in: "tab-1", now: Date(timeIntervalSince1970: 4))
    _ = store.closePaneContent("pane-2", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    XCTAssertEqual(
      recorder.events,
      [
        .focused("pane-2", Date(timeIntervalSince1970: 4)),
        .focused("pane-1", Date(timeIntervalSince1970: 5)),
        .closed("pane-2", Date(timeIntervalSince1970: 5)),
      ]
    )
    XCTAssertEqual(recorder.contexts.map(\.workspaceTabID), ["tab-1", "tab-1", "tab-1"])
    XCTAssertEqual(recorder.contexts.map(\.paneKind), [.terminal, .terminal, .terminal])
    XCTAssertEqual(
      recorder.contexts.map(\.previousFocusedPaneContentID), ["pane-1", "pane-2", "pane-2"])
    XCTAssertEqual(recorder.contexts.map(\.selectedSlotID), ["slot-2", "slot-1", "slot-1"])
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

  func testCloseLastTabIsRejected() {
    let store = WorkspaceTabStore()

    XCTAssertEqual(store.closeTab(store.selectedTabID), .lastTabRejected)
    XCTAssertEqual(store.tabs.count, 1)
  }

  func testInitialAndCreatedTabsFocusPlaceholderTerminalPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.focusState.focusHistory, ["pane-1"])

    _ = store.createTab()

    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-2")
    XCTAssertEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
    XCTAssertEqual(store.selectedTab?.focusState.focusHistory, ["pane-2"])
  }

  func testFocusPaneContentUpdatesTabFocusState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    let result = store.focusPaneContent(placeholder.paneContent.id, in: "tab-1")

    XCTAssertEqual(result, .focused("pane-2"))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-2")
    XCTAssertEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
    XCTAssertEqual(store.selectedTab?.focusState.focusHistory, ["pane-2", "pane-1"])
  }

  func testCloseFocusedPaneRestoresPreviousFocusAndRemovesLayoutContent() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    _ = store.focusPaneContent("pane-2", in: "tab-1")

    let result = store.closePaneContent("pane-2", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    XCTAssertEqual(result, .closed(closedPaneContentID: "pane-2", focusedPaneContentID: "pane-1"))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.map(\.contentIDs), [["pane-1"]])
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.updatedAt, Date(timeIntervalSince1970: 5))
  }

  func testCloseFocusedPaneFallsBackToSameSlotBeforeFirstSurvivingPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let otherSlotPane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: otherSlotPane.paneContent.id),
      appendingPaneContent: otherSlotPane.paneContent
    )
    let sameSlotPane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      sameSlotFallbackSnapshot(
        selectedSlotID: "slot-1",
        otherSlotPaneID: otherSlotPane.paneContent.id,
        sameSlotPaneID: sameSlotPane.paneContent.id
      ),
      appendingPaneContent: sameSlotPane.paneContent
    )

    let result = store.closePaneContent("pane-1", in: "tab-1")

    XCTAssertEqual(result, .closed(closedPaneContentID: "pane-1", focusedPaneContentID: "pane-3"))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-3")
  }

  func testCloseMaximizedPaneClearsMaximizedState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    XCTAssertEqual(store.toggleMaximizedPane("pane-1", in: "tab-1"), .maximized("pane-1"))
    XCTAssertEqual(store.selectedTab?.maximizedPaneContentID, "pane-1")

    _ = store.closePaneContent("pane-1", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    XCTAssertNil(store.selectedTab?.maximizedPaneContentID)
  }

  func testCloseFocusedPaneSelectsSlotAndContentForRestoredHistoryFocus() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let firstSlotSurvivor = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      oneSlotStackSnapshot(secondPaneID: firstSlotSurvivor.paneContent.id),
      appendingPaneContent: firstSlotSurvivor.paneContent
    )
    let middlePane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoSlotStackSnapshot(
        selectedSlotID: "slot-1",
        firstSlotSecondPaneID: firstSlotSurvivor.paneContent.id,
        secondSlotID: middlePane.slotID,
        secondSlotPaneID: middlePane.paneContent.id
      ),
      appendingPaneContent: middlePane.paneContent
    )
    let historyPane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      threeSlotSnapshot(
        selectedSlotID: "slot-1",
        firstSlotSecondPaneID: firstSlotSurvivor.paneContent.id,
        middleSlotID: middlePane.slotID,
        middlePaneID: middlePane.paneContent.id,
        lastSlotID: historyPane.slotID,
        lastPaneID: historyPane.paneContent.id
      ),
      appendingPaneContent: historyPane.paneContent
    )
    _ = store.focusPaneContent(historyPane.paneContent.id, in: "tab-1")
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent("pane-1", in: "tab-1")

    XCTAssertEqual(
      result,
      .closed(closedPaneContentID: "pane-1", focusedPaneContentID: historyPane.paneContent.id))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, historyPane.paneContent.id)
    assertSelectedLayoutFocus(
      store.selectedTab, paneID: historyPane.paneContent.id, slotID: historyPane.slotID)
  }

  func testCloseFocusedTerminalClearsTerminalLikeContextWhenHistoryFallbackIsBrowser() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let browserPlaceholder = store.reservePlaceholderPaneIdentity()
    let browser = PaneContentRecord(
      id: browserPlaceholder.paneContent.id,
      displayIndex: browserPlaceholder.paneContent.displayIndex,
      kind: .browser,
      fallbackTitle: "Browser 2"
    )
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: browserPlaceholder.slotID, secondPaneID: browser.id),
      appendingPaneContent: browser
    )
    _ = store.focusPaneContent(browser.id, in: "tab-1")
    let neverFocusedTerminal = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoSlotStackSnapshot(
        selectedSlotID: "slot-1",
        firstSlotSecondPaneID: browser.id,
        secondSlotID: neverFocusedTerminal.slotID,
        secondSlotPaneID: neverFocusedTerminal.paneContent.id
      ),
      appendingPaneContent: neverFocusedTerminal.paneContent
    )
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent("pane-1", in: "tab-1")

    XCTAssertEqual(result, .closed(closedPaneContentID: "pane-1", focusedPaneContentID: browser.id))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, browser.id)
    XCTAssertNil(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    XCTAssertEqual(store.selectedTab?.focusState.focusHistory, [browser.id])
  }

  func testCloseFocusedPaneFallsBackToNearestLayoutPaneBeforeFirstSurvivingPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let firstSlotSurvivor = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      oneSlotStackSnapshot(secondPaneID: firstSlotSurvivor.paneContent.id),
      appendingPaneContent: firstSlotSurvivor.paneContent
    )
    let middlePane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoSlotStackSnapshot(
        selectedSlotID: "slot-1",
        firstSlotSecondPaneID: firstSlotSurvivor.paneContent.id,
        secondSlotID: middlePane.slotID,
        secondSlotPaneID: middlePane.paneContent.id
      ),
      appendingPaneContent: middlePane.paneContent
    )
    let lastPane = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      threeSlotSnapshot(
        selectedSlotID: lastPane.slotID,
        firstSlotSecondPaneID: firstSlotSurvivor.paneContent.id,
        middleSlotID: middlePane.slotID,
        middlePaneID: middlePane.paneContent.id,
        lastSlotID: lastPane.slotID,
        lastPaneID: lastPane.paneContent.id
      ),
      appendingPaneContent: lastPane.paneContent
    )
    _ = store.focusPaneContent(lastPane.paneContent.id, in: "tab-1")
    _ = store.closePaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent(lastPane.paneContent.id, in: "tab-1")

    XCTAssertEqual(result, .closed(closedPaneContentID: "pane-4", focusedPaneContentID: "pane-3"))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-3")
  }

  func testCloseLastPaneContentIsRejected() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let result = store.closePaneContent("pane-1", in: "tab-1")

    XCTAssertEqual(result, .lastPaneRejected)
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
  }

  func testReplaceFocusedPaneFocusesReplacementAndPreservesSlot() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let replacement = PaneContentRecord(
      id: "pane-replacement",
      displayIndex: 1,
      kind: .browser,
      fallbackTitle: "Browser 1"
    )

    let result = store.replacePaneContent(
      "pane-1",
      with: replacement,
      in: "tab-1",
      now: Date(timeIntervalSince1970: 6)
    )

    XCTAssertEqual(
      result, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-replacement"))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-replacement"])
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.first?.id, "slot-1")
    XCTAssertEqual(
      store.selectedTab?.layoutState.slotRecords.first?.contentIDs, ["pane-replacement"])
    XCTAssertEqual(
      store.selectedTab?.layoutState.slotRecords.first?.selectedContentID, "pane-replacement")
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-replacement")
    XCTAssertNil(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
  }

  func testReplacePaneContentRecordsCloseForOldPaneAfterSuccessfulReplacementOnly() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    let duplicateReplacement = PaneContentRecord(
      id: placeholder.paneContent.id,
      displayIndex: 1,
      kind: .browser,
      fallbackTitle: "Browser 1"
    )
    let validReplacement = PaneContentRecord(
      id: "pane-replacement",
      displayIndex: 1,
      kind: .browser,
      fallbackTitle: "Browser 1"
    )

    let duplicateResult = store.replacePaneContent(
      "pane-1",
      with: duplicateReplacement,
      in: "tab-1",
      now: Date(timeIntervalSince1970: 6)
    )
    let replaceResult = store.replacePaneContent(
      "pane-1",
      with: validReplacement,
      in: "tab-1",
      now: Date(timeIntervalSince1970: 7)
    )

    XCTAssertEqual(duplicateResult, .duplicatePaneContentID("pane-2"))
    XCTAssertEqual(
      replaceResult, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-replacement"))
    XCTAssertEqual(
      recorder.events,
      [
        .focused("pane-replacement", Date(timeIntervalSince1970: 7)),
        .closed("pane-1", Date(timeIntervalSince1970: 7)),
      ]
    )
  }

  func testReplacePaneContentWithSameIDDoesNotRecordCloseForLivePane() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let replacement = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .browser,
      fallbackTitle: "Browser 1"
    )

    let result = store.replacePaneContent(
      "pane-1",
      with: replacement,
      in: "tab-1",
      now: Date(timeIntervalSince1970: 7)
    )

    XCTAssertEqual(result, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1"))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    XCTAssertEqual(recorder.events, [])
  }

  func testMovePaneContentPreservesContentIDAndFocus() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    let result = store.movePaneContent("pane-1", to: placeholder.slotID, in: "tab-1")

    XCTAssertEqual(result, .moved(paneContentID: "pane-1", targetSlotID: "slot-2"))
    XCTAssertEqual(store.selectedTab?.layoutState.root, .leaf(slotID: "slot-2"))
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.map(\.id), ["slot-2"])
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords[0].contentIDs, ["pane-2", "pane-1"])
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }

  func testMoveNonFocusedPaneKeepsLayoutSelectionOnFocusedPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    let result = store.movePaneContent(placeholder.paneContent.id, to: "slot-1", in: "tab-1")

    XCTAssertEqual(
      result, .moved(paneContentID: placeholder.paneContent.id, targetSlotID: "slot-1"))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    assertSelectedLayoutFocus(store.selectedTab, paneID: "pane-1", slotID: "slot-1")
  }

  func testFocusMissingPaneRecordsStableLifecycleFailure() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )

    let result = store.focusPaneContent(
      "pane-missing", in: "tab-1", now: Date(timeIntervalSince1970: 8))

    XCTAssertEqual(result, .notFound("pane-missing"))
    XCTAssertEqual(
      recorder.events,
      [.failed("pane-missing", "pane_focus_missing", Date(timeIntervalSince1970: 8))])
    XCTAssertEqual(recorder.contexts.last?.workspaceTabID, "tab-1")
    XCTAssertEqual(recorder.contexts.last?.previousFocusedPaneContentID, "pane-1")
    XCTAssertEqual(recorder.contexts.last?.selectedSlotID, "slot-1")
    XCTAssertEqual(recorder.contexts.last?.diagnosticCode, "pane_focus_missing")
  }

  func testIgnoredPaneFocusCallbackRecordsStableLifecycleFailureContext() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )

    store.recordIgnoredPaneFocusCallback(
      paneID: nil,
      in: "tab-1",
      selectedSlotID: "slot-stale",
      now: Date(timeIntervalSince1970: 9)
    )

    XCTAssertEqual(
      recorder.events, [.failed(nil, "pane_focus_stale_callback", Date(timeIntervalSince1970: 9))])
    XCTAssertEqual(recorder.contexts.last?.workspaceTabID, "tab-1")
    XCTAssertEqual(recorder.contexts.last?.selectedSlotID, "slot-stale")
    XCTAssertEqual(recorder.contexts.last?.diagnosticCode, "pane_focus_stale_callback")
  }

  func testReconcileFocusRestoresAfterLayoutDrift() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    _ = store.focusPaneContent("pane-2", in: "tab-1")
    _ = store.closePaneContent("pane-2", in: "tab-1")

    let result = store.reconcileFocus(in: "tab-1")

    XCTAssertEqual(result, .unchanged("pane-1"))
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-1")
    XCTAssertEqual(store.selectedTab?.focusState.focusHistory, ["pane-1"])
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

private func twoPaneSnapshotWithoutSelectedContent(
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
        selectedContentID: nil,
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 1)
      ),
      PaneSlotRecord(
        id: "slot-2",
        contentIDs: [secondPaneID],
        selectedContentID: nil,
        createdAt: Date(timeIntervalSince1970: 2),
        updatedAt: Date(timeIntervalSince1970: 2)
      ),
    ]
  )
}

private func oneSlotStackSnapshot(secondPaneID: PaneContentID) -> WorkspaceTabLayoutState {
  WorkspaceTabLayoutState(
    root: .leaf(slotID: "slot-1"),
    selectedSlotID: "slot-1",
    slotRecords: [
      PaneSlotRecord(
        id: "slot-1",
        contentIDs: ["pane-1", secondPaneID],
        selectedContentID: "pane-1",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2)
      )
    ]
  )
}

private func twoSlotStackSnapshot(
  selectedSlotID: PaneSlotID,
  firstSlotSecondPaneID: PaneContentID,
  secondSlotID: PaneSlotID,
  secondSlotPaneID: PaneContentID
) -> WorkspaceTabLayoutState {
  WorkspaceTabLayoutState(
    root: .split(
      SerializedSplitLayoutBranch(
        id: "split-1",
        axis: .horizontal,
        ratio: 0.5,
        first: .leaf(slotID: "slot-1"),
        second: .leaf(slotID: secondSlotID)
      )
    ),
    selectedSlotID: selectedSlotID,
    slotRecords: [
      PaneSlotRecord(
        id: "slot-1",
        contentIDs: ["pane-1", firstSlotSecondPaneID],
        selectedContentID: "pane-1",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2)
      ),
      PaneSlotRecord(
        id: secondSlotID,
        contentIDs: [secondSlotPaneID],
        selectedContentID: secondSlotPaneID,
        createdAt: Date(timeIntervalSince1970: 3),
        updatedAt: Date(timeIntervalSince1970: 3)
      ),
    ]
  )
}

private func sameSlotFallbackSnapshot(
  selectedSlotID: PaneSlotID,
  otherSlotPaneID: PaneContentID,
  sameSlotPaneID: PaneContentID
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
        contentIDs: ["pane-1", sameSlotPaneID],
        selectedContentID: "pane-1",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 3)
      ),
      PaneSlotRecord(
        id: "slot-2",
        contentIDs: [otherSlotPaneID],
        selectedContentID: otherSlotPaneID,
        createdAt: Date(timeIntervalSince1970: 2),
        updatedAt: Date(timeIntervalSince1970: 2)
      ),
    ]
  )
}

private func threeSlotSnapshot(
  selectedSlotID: PaneSlotID,
  firstSlotSecondPaneID: PaneContentID,
  middleSlotID: PaneSlotID,
  middlePaneID: PaneContentID,
  lastSlotID: PaneSlotID,
  lastPaneID: PaneContentID
) -> WorkspaceTabLayoutState {
  WorkspaceTabLayoutState(
    root: .split(
      SerializedSplitLayoutBranch(
        id: "split-1",
        axis: .horizontal,
        ratio: 0.5,
        first: .leaf(slotID: "slot-1"),
        second: .split(
          SerializedSplitLayoutBranch(
            id: "split-2",
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(slotID: middleSlotID),
            second: .leaf(slotID: lastSlotID)
          )
        )
      )
    ),
    selectedSlotID: selectedSlotID,
    slotRecords: [
      PaneSlotRecord(
        id: "slot-1",
        contentIDs: ["pane-1", firstSlotSecondPaneID],
        selectedContentID: "pane-1",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 2)
      ),
      PaneSlotRecord(
        id: middleSlotID,
        contentIDs: [middlePaneID],
        selectedContentID: middlePaneID,
        createdAt: Date(timeIntervalSince1970: 3),
        updatedAt: Date(timeIntervalSince1970: 3)
      ),
      PaneSlotRecord(
        id: lastSlotID,
        contentIDs: [lastPaneID],
        selectedContentID: lastPaneID,
        createdAt: Date(timeIntervalSince1970: 4),
        updatedAt: Date(timeIntervalSince1970: 4)
      ),
    ]
  )
}

private func assertSelectedLayoutFocus(
  _ tab: WorkspaceTabRecord?,
  paneID: PaneContentID,
  slotID: PaneSlotID,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  XCTAssertEqual(tab?.layoutState.selectedSlotID, slotID, file: file, line: line)
  XCTAssertEqual(
    tab?.layoutState.slotRecords.first { $0.id == slotID }?.selectedContentID,
    paneID,
    file: file,
    line: line
  )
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

private enum PaneLifecycleEvent: Equatable {
  case mounted(PaneContentID, Date)
  case focused(PaneContentID, Date)
  case closed(PaneContentID, Date)
  case failed(PaneContentID?, String, Date)
}

private final class RecordingPaneContentLifecycleRecorder: PaneContentLifecycleRecording {
  private(set) var events: [PaneLifecycleEvent] = []
  private(set) var contexts: [PaneContentLifecycleContext] = []

  func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    contexts.append(context)
    events.append(.mounted(paneID, date))
  }

  func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    contexts.append(context)
    events.append(.focused(paneID, date))
  }

  func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    contexts.append(context)
    events.append(.closed(paneID, date))
  }

  func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date) {
    contexts.append(context)
    events.append(.failed(paneID, context.diagnosticCode ?? "", date))
  }
}
