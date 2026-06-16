import IbudoCore
import XCTest

@testable import IbudoPaneRuntime

@MainActor
final class WorkspaceTabTerminalContextTests: XCTestCase {
  func testInitialTerminalRecordsDefaultTerminalCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/Users/example")
    XCTAssertNil(store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD)
  }

  func testSplitTerminalInheritsLastFocusedTerminalEffectiveCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/repo", reportedCWD: "/repo/subdir"))

    let reserved = store.reservePlaceholderPaneIdentity()

    XCTAssertEqual(reserved.paneContent.terminalContext?.requestedCWD, "/repo/subdir")
    XCTAssertNil(reserved.paneContent.terminalContext?.reportedCWD)
  }

  func testReportedTerminalCWDUpdatesEffectiveCWDForFutureSplits() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    XCTAssertTrue(store.recordTerminalReportedCWD("/repo/subdir", for: "pane-1"))

    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/Users/example")
    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD, "/repo/subdir")

    let reserved = store.reservePlaceholderPaneIdentity()

    XCTAssertEqual(reserved.paneContent.terminalContext?.requestedCWD, "/repo/subdir")
  }

  func testSplitTerminalCanInheritExplicitSourcePaneCWDWhenFocusStateIsStale() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    let sourcePane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/repo/source"),
      fallbackTitle: "Terminal 1"
    )
    XCTAssertEqual(
      store.replacePaneContent("pane-1", with: sourcePane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1")
    )
    let staleFocusedPane = store.reservePlaceholderPaneIdentity()
    var staleFocusedPaneContent = staleFocusedPane.paneContent
    staleFocusedPaneContent.terminalContext = TerminalPaneContext(requestedCWD: "/repo/stale")
    _ = store.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(
        selectedSlotID: staleFocusedPane.slotID,
        secondPaneID: staleFocusedPaneContent.id
      ),
      appendingPaneContent: staleFocusedPaneContent
    )
    _ = store.focusPaneContent(staleFocusedPaneContent.id, in: "tab-1")

    let reserved = store.reservePlaceholderPaneIdentity(
      for: "tab-1",
      inheritingFrom: "pane-1"
    )

    XCTAssertEqual(reserved.paneContent.terminalContext?.requestedCWD, "/repo/source")
  }

  func testNewWorkspaceTabInheritsSelectedTabLastFocusedTerminalEffectiveCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/repo"))

    _ = store.createTab()

    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo")
  }

  func testPaneRuntimeKeepsInheritedCWDWithoutFilesystemValidation() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/fallback"
    )
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/missing/inherited/cwd"))

    _ = store.createTab()

    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD,
      "/missing/inherited/cwd"
    )
  }

  func testFallbackCWDResolutionIsRecordedAsDefaultTerminalCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/fallback"
    )

    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/Users/fallback")
  }

  func testReplaceExitedTerminalCreatesFreshTerminalWithRequestedCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    let result = store.replaceExitedTerminalWithFreshTerminal(
      paneContentID: "pane-1",
      requestedCWD: "/repo"
    )

    XCTAssertEqual(result, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-2"))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo")
    XCTAssertEqual(store.selectedTab?.focusState.focusedPaneContentID, "pane-2")
    XCTAssertEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "pane-2")
  }

  func testReplaceExitedTerminalRejectsNonTerminalPane() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    let browserPane = PaneContentRecord(
      id: "browser-pane",
      displayIndex: 1,
      kind: .browser,
      fallbackTitle: "Browser 1"
    )
    _ = store.replacePaneContent("pane-1", with: browserPane, in: "tab-1")

    let result = store.replaceExitedTerminalWithFreshTerminal(
      paneContentID: "browser-pane",
      requestedCWD: "/repo"
    )

    XCTAssertEqual(result, .notTerminal("browser-pane"))
    XCTAssertEqual(store.selectedTab?.paneContents.first?.kind, .browser)
    XCTAssertNil(store.selectedTab?.paneContents.first?.terminalContext)
  }

  func testReplaceExitedTerminalAllocatesFreshIDWhenNextCandidateAlreadyExists() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    let insertedTerminal = PaneContentRecord(
      id: "pane-2",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/old"),
      fallbackTitle: "Terminal 1"
    )
    _ = store.replacePaneContent("pane-1", with: insertedTerminal, in: "tab-1")

    let result = store.replaceExitedTerminalWithFreshTerminal(
      paneContentID: "pane-2",
      requestedCWD: "/repo"
    )

    XCTAssertEqual(result, .replaced(oldPaneContentID: "pane-2", newPaneContentID: "pane-3"))
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-3"])
    XCTAssertEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo")
  }

  func testCreateTabDoesNotReuseFreshReplacementPaneID() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    let replacementResult = store.replaceExitedTerminalWithFreshTerminal(
      paneContentID: "pane-1",
      requestedCWD: "/repo"
    )

    _ = store.createTab()

    let paneIDs = store.tabs.flatMap { tab in tab.paneContents.map(\.id) }
    XCTAssertEqual(
      replacementResult, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-2"))
    XCTAssertEqual(Set(paneIDs).count, paneIDs.count)
    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertNotEqual(store.selectedTab?.paneContents.first?.id, "pane-2")
  }

  func testReplacePaneContentRejectsDuplicateIDFromAnotherTab() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    _ = store.createTab()
    let replacement = PaneContentRecord(
      id: "pane-2",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/other"),
      fallbackTitle: "Terminal 1"
    )

    let result = store.replacePaneContent("pane-1", with: replacement, in: "tab-1")

    XCTAssertEqual(result, .duplicatePaneContentID("pane-2"))
    XCTAssertEqual(store.tabs.flatMap { tab in tab.paneContents.map(\.id) }, ["pane-1", "pane-2"])
  }

  private static func twoPaneSnapshot(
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
}
