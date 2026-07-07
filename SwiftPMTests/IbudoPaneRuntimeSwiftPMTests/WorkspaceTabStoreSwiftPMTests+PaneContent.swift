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
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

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
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    let result = store.focusPaneContent(placeholder.paneContent.id, in: "tab-1")

    expectEqual(result, .focused("pane-2"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
    expectEqual(store.selectedTab?.focusState.focusHistory, ["pane-2", "pane-1"])
  }

  @Test func testCloseFocusedPaneRestoresPreviousFocusAndRemovesLayoutContent() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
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

    expectEqual(result, .closed(closedPaneContentID: "pane-1", selectedPaneContentID: "pane-3"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-3")
  }

  @Test func testCloseMaximizedPaneClearsMaximizedState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    expectEqual(store.toggleMaximizedPane("pane-1", in: "tab-1"), .maximized("pane-1"))
    expectEqual(store.selectedTab?.maximizedPaneContentID, "pane-1")

    _ = store.closePaneContent("pane-1", in: "tab-1", now: Date(timeIntervalSince1970: 5))

    #expect(store.selectedTab?.maximizedPaneContentID == nil)
  }

  @Test func testCloseFocusedPaneSelectsSlotAndContentForRestoredHistoryFocus() {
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
        ThreeSlotSnapshotInput(
          selectedSlotID: "slot-1",
          firstSlotSecondPaneID: firstSlotSurvivor.paneContent.id,
          middleSlotID: middlePane.slotID,
          middlePaneID: middlePane.paneContent.id,
          lastSlotID: historyPane.slotID,
          lastPaneID: historyPane.paneContent.id
        )
      ),
      appendingPaneContent: historyPane.paneContent
    )
    _ = store.focusPaneContent(historyPane.paneContent.id, in: "tab-1")
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent("pane-1", in: "tab-1")

    expectEqual(
      result,
      .closed(closedPaneContentID: "pane-1", selectedPaneContentID: historyPane.paneContent.id))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, historyPane.paneContent.id)
    assertSelectedLayoutFocus(
      store.selectedTab, paneID: historyPane.paneContent.id, slotID: historyPane.slotID)
  }

  @Test func testCloseFocusedTerminalClearsTerminalLikeContextWhenHistoryFallbackIsBrowser() {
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

    expectEqual(result, .closed(closedPaneContentID: "pane-1", selectedPaneContentID: browser.id))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, browser.id)
    #expect(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID == nil)
    expectEqual(store.selectedTab?.focusState.focusHistory, [browser.id])
  }

  @Test func testCloseFocusedPaneFallsBackToNearestLayoutPaneBeforeFirstSurvivingPane() {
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
        ThreeSlotSnapshotInput(
          selectedSlotID: lastPane.slotID,
          firstSlotSecondPaneID: firstSlotSurvivor.paneContent.id,
          middleSlotID: middlePane.slotID,
          middlePaneID: middlePane.paneContent.id,
          lastSlotID: lastPane.slotID,
          lastPaneID: lastPane.paneContent.id
        )
      ),
      appendingPaneContent: lastPane.paneContent
    )
    _ = store.focusPaneContent(lastPane.paneContent.id, in: "tab-1")
    _ = store.closePaneContent("pane-1", in: "tab-1")

    let result = store.closePaneContent(lastPane.paneContent.id, in: "tab-1")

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
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    let result = store.movePaneContent("pane-1", to: placeholder.slotID, in: "tab-1")

    expectEqual(result, .moved(paneContentID: "pane-1", targetSlotID: "slot-2"))
    expectEqual(store.selectedTab?.layoutState.root, .leaf(slotID: "slot-2"))
    expectEqual(store.selectedTab?.layoutState.slotRecords.map(\.id), ["slot-2"])
    expectEqual(store.selectedTab?.layoutState.slotRecords[0].contentIDs, ["pane-2", "pane-1"])
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }

  @Test func testMoveNonFocusedPaneKeepsLayoutSelectionOnFocusedPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: "slot-1", secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    let result = store.movePaneContent(placeholder.paneContent.id, to: "slot-1", in: "tab-1")

    expectEqual(
      result, .moved(paneContentID: placeholder.paneContent.id, targetSlotID: "slot-1"))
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
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      twoPaneSnapshot(selectedSlotID: placeholder.slotID, secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    _ = store.focusPaneContent("pane-2", in: "tab-1")
    _ = store.closePaneContent("pane-2", in: "tab-1")

    let result = store.reconcileFocus(in: "tab-1")

    expectEqual(result, .unchanged("pane-1"))
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-1")
    expectEqual(store.selectedTab?.focusState.focusHistory, ["pane-1"])
  }
}
