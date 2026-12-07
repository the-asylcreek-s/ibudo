import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func testPaneFocusAndCloseEmitLifecycleRecorderEvents() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: secondPaneID)
    )
    recorder.reset()

    _ = store.focusPaneContent("pane-2", in: "tab-1", now: Date(timeIntervalSince1970: 4))
    _ = store.closePaneContent("pane-2", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    expectEqual(
      recorder.events,
      [
        .focused("pane-2", Date(timeIntervalSince1970: 4)),
        .focused("pane-1", Date(timeIntervalSince1970: 5)),
        .closed("pane-2", Date(timeIntervalSince1970: 5)),
      ]
    )
    expectEqual(recorder.contexts.map(\.workspaceTabID), ["tab-1", "tab-1", "tab-1"])
    expectEqual(recorder.contexts.map(\.paneKind), [.terminal, .terminal, .terminal])
    expectEqual(
      recorder.contexts.map(\.previousFocusedPaneContentID), ["pane-1", "pane-2", "pane-2"])
    expectEqual(recorder.contexts.map(\.selectedSlotID), ["slot-2", "slot-1", "slot-1"])
  }

  @Test func testInitialAndCreatedTabsFocusPlaceholderTerminalPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-1")
    expectEqual(store.selectedTab?.focusState.focusHistory, ["pane-1"])

    _ = store.createTab()

    expectEqual(store.selectedTabID, "tab-2")
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
    expectEqual(store.selectedTab?.focusState.focusHistory, ["pane-2"])
  }

  @Test func testFocusPaneContentUpdatesTabFocusState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: secondPaneID)
    )

    let result = store.focusPaneContent(secondPaneID, in: "tab-1")

    expectEqual(result, .focused("pane-2"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
    expectEqual(store.selectedTab?.focusState.focusHistory, ["pane-2", "pane-1"])
  }

  @Test func testCloseFocusedPaneRestoresPreviousFocusAndRemovesLayoutContent() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-2", secondPaneID: secondPaneID)
    )
    _ = store.focusPaneContent("pane-2", in: "tab-1")

    let result = store.closePaneContent("pane-2", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    expectEqual(result, .closed(closedPaneContentID: "pane-2", selectedPaneContentID: "pane-1"))
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    expectEqual(store.selectedTab?.layoutState.slotRecords.map(\.contentIDs), [["pane-1"]])
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-1")
    expectEqual(store.selectedTab?.updatedAt, Date(timeIntervalSince1970: 5))
  }

  @Test func testCloseFocusedPaneFallsBackToSameSlotBeforeFirstSurvivingPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let otherSlotPaneID) = store.createLocalTerminalPane(),
      case .created(let sameSlotPaneID) = store.createLocalTerminalPane()
    else {
      Issue.record("Expected terminal panes")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      sameSlotFallbackSnapshot(
        selectedSlotID: "slot-1",
        otherSlotPaneID: otherSlotPaneID,
        sameSlotPaneID: sameSlotPaneID
      )
    )

    let result = store.closePaneContent("pane-1", in: "tab-1")

    expectEqual(result, .closed(closedPaneContentID: "pane-1", selectedPaneContentID: "pane-3"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-3")
  }

  @Test func testCloseMaximizedPaneClearsMaximizedState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-2", secondPaneID: secondPaneID)
    )

    expectEqual(store.toggleMaximizedPane("pane-1", in: "tab-1"), .maximized("pane-1"))
    expectEqual(store.selectedTab?.maximizedPaneContentID, "pane-1")

    _ = store.closePaneContent("pane-1", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    #expect(store.selectedTab?.maximizedPaneContentID == nil)
  }

  @Test func testCloseFocusedPaneSelectsSlotAndContentForRestoredHistoryFocus() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let firstSlotSurvivorID) = store.createLocalTerminalPane(),
      case .created(let middlePaneID) = store.createLocalTerminalPane(),
      case .created(let historyPaneID) = store.createLocalTerminalPane()
    else {
      Issue.record("Expected terminal panes")
      return
    }
    let middleSlotID: PaneSlotID = "slot-2"
    let lastSlotID: PaneSlotID = "slot-3"
    _ = store.applyBonsplitLayoutSnapshot(
      threeSlotSnapshot(
        ThreeSlotSnapshotInput(
          selectedSlotID: "slot-1",
          firstSlotSecondPaneID: firstSlotSurvivorID,
          middleSlotID: middleSlotID,
          middlePaneID: middlePaneID,
          lastSlotID: lastSlotID,
          lastPaneID: historyPaneID
        )
      )
    )
    _ = store.focusPaneContent(historyPaneID, in: "tab-1")
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent("pane-1", in: "tab-1")

    expectEqual(
      result,
      .closed(closedPaneContentID: "pane-1", selectedPaneContentID: historyPaneID))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, historyPaneID)
    assertSelectedLayoutFocus(
      store.selectedTab, paneID: historyPaneID, slotID: lastSlotID)
  }

  @Test func testCloseFocusedTerminalClearsTerminalLikeContextWhenHistoryFallbackIsBrowser() {
    let browserID: PaneContentID = "pane-2"
    let neverFocusedTerminalID: PaneContentID = "pane-3"
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: twoSlotStackSnapshot(
        selectedSlotID: "slot-1",
        firstSlotSecondPaneID: browserID,
        secondSlotID: "slot-2",
        secondSlotPaneID: neverFocusedTerminalID
      ),
      paneContents: [
        PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1"),
        PaneContentRecord(id: browserID, displayIndex: 2, kind: .browser, fallbackTitle: "Browser 2"),
        PaneContentRecord(
          id: neverFocusedTerminalID, displayIndex: 3, kind: .terminal, fallbackTitle: "Terminal 3"),
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-1",
        lastFocusedTerminalLikePaneContentID: "pane-1",
        focusHistory: ["pane-1", browserID]
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1")

    let result = store.closePaneContent("pane-1", in: "tab-1")

    expectEqual(result, .closed(closedPaneContentID: "pane-1", selectedPaneContentID: browserID))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, browserID)
    #expect(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID == nil)
    expectEqual(store.selectedTab?.focusState.focusHistory, [browserID])
  }

  @Test func testCloseFocusedPaneFallsBackToNearestLayoutPaneBeforeFirstSurvivingPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let firstSlotSurvivorID) = store.createLocalTerminalPane(),
      case .created(let middlePaneID) = store.createLocalTerminalPane(),
      case .created(let lastPaneID) = store.createLocalTerminalPane()
    else {
      Issue.record("Expected terminal panes")
      return
    }
    let middleSlotID: PaneSlotID = "slot-2"
    let lastSlotID: PaneSlotID = "slot-3"
    _ = store.applyBonsplitLayoutSnapshot(
      threeSlotSnapshot(
        ThreeSlotSnapshotInput(
          selectedSlotID: lastSlotID,
          firstSlotSecondPaneID: firstSlotSurvivorID,
          middleSlotID: middleSlotID,
          middlePaneID: middlePaneID,
          lastSlotID: lastSlotID,
          lastPaneID: lastPaneID
        )
      )
    )
    _ = store.focusPaneContent(lastPaneID, in: "tab-1")
    _ = store.closePaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent(lastPaneID, in: "tab-1")

    expectEqual(result, .closed(closedPaneContentID: "pane-4", selectedPaneContentID: "pane-3"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-3")
  }

  @Test func testCloseLastPaneContentIsRejected() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let result = store.closePaneContent("pane-1", in: "tab-1")

    expectEqual(result, .lastPaneRejected)
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
  }

  @Test func testReplaceFocusedPaneFocusesReplacementAndPreservesSlot() {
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

    expectEqual(
      result, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-replacement"))
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-replacement"])
    expectEqual(store.selectedTab?.layoutState.slotRecords.first?.id, "slot-1")
    expectEqual(
      store.selectedTab?.layoutState.slotRecords.first?.contentIDs, ["pane-replacement"])
    expectEqual(
      store.selectedTab?.layoutState.slotRecords.first?.selectedContentID, "pane-replacement")
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-replacement")
    #expect(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID == nil)
  }

  @Test func testReplacePaneContentRecordsCloseForOldPaneAfterSuccessfulReplacementOnly() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: secondPaneID)
    )
    recorder.reset()
    let duplicateReplacement = PaneContentRecord(
      id: secondPaneID,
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

    expectEqual(duplicateResult, .duplicatePaneContentID("pane-2"))
    expectEqual(
      replaceResult, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-replacement"))
    expectEqual(
      recorder.events,
      [
        .focused("pane-replacement", Date(timeIntervalSince1970: 7)),
        .closed("pane-1", Date(timeIntervalSince1970: 7)),
      ]
    )
  }

  @Test func testReplacePaneContentWithSameIDDoesNotRecordCloseForLivePane() {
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

    expectEqual(result, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1"))
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(recorder.events, [])
  }

  @Test func testMovePaneContentPreservesContentIDAndFocus() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: secondPaneID)
    )

    let result = store.movePaneContent("pane-1", to: "slot-2", in: "tab-1")

    expectEqual(result, .moved(paneContentID: "pane-1", targetSlotID: "slot-2"))
    expectEqual(store.selectedTab?.layoutState.root, .leaf(slotID: "slot-2"))
    expectEqual(store.selectedTab?.layoutState.slotRecords.map(\.id), ["slot-2"])
    expectEqual(store.selectedTab?.layoutState.slotRecords[0].contentIDs, ["pane-2", "pane-1"])
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }

  @Test func testMoveNonFocusedPaneKeepsLayoutSelectionOnFocusedPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: secondPaneID)
    )

    let result = store.movePaneContent(secondPaneID, to: "slot-1", in: "tab-1")

    expectEqual(
      result, .moved(paneContentID: secondPaneID, targetSlotID: "slot-1"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    assertSelectedLayoutFocus(store.selectedTab, paneID: "pane-1", slotID: "slot-1")
  }

  @Test func testFocusMissingPaneRecordsStableLifecycleFailure() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )

    let result = store.focusPaneContent(
      "pane-missing", in: "tab-1", now: Date(timeIntervalSince1970: 8))

    expectEqual(result, .notFound("pane-missing"))
    expectEqual(
      recorder.events,
      [.failed("pane-missing", "pane_focus_missing", Date(timeIntervalSince1970: 8))])
    expectEqual(recorder.contexts.last?.workspaceTabID, "tab-1")
    expectEqual(recorder.contexts.last?.previousFocusedPaneContentID, "pane-1")
    expectEqual(recorder.contexts.last?.selectedSlotID, "slot-1")
    expectEqual(recorder.contexts.last?.diagnosticCode, "pane_focus_missing")
  }

  @Test func testIgnoredPaneFocusCallbackRecordsStableLifecycleFailureContext() {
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

    expectEqual(
      recorder.events, [.failed(nil, "pane_focus_stale_callback", Date(timeIntervalSince1970: 9))])
    expectEqual(recorder.contexts.last?.workspaceTabID, "tab-1")
    expectEqual(recorder.contexts.last?.selectedSlotID, "slot-stale")
    expectEqual(recorder.contexts.last?.diagnosticCode, "pane_focus_stale_callback")
  }

  @Test func testReconcileFocusRestoresAfterLayoutDrift() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      Issue.record("Expected second pane")
      return
    }
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-2", secondPaneID: secondPaneID)
    )
    _ = store.focusPaneContent("pane-2", in: "tab-1")
    _ = store.closePaneContent("pane-2", in: "tab-1")

    let result = store.reconcileFocus(in: "tab-1")

    expectEqual(result, .unchanged("pane-1"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.focusState.focusHistory, ["pane-1"])
  }
}
