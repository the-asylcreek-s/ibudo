import IbudoCore
import IbudoPaneRuntime
import XCTest

extension WorkspaceTabStoreTests {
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
}
