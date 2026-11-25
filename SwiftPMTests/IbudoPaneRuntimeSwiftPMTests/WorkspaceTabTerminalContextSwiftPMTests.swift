import IbudoCore
import Foundation
import Testing

@testable import IbudoPaneRuntime

@MainActor
struct WorkspaceTabTerminalContextSwiftPMTests {
  @Test func testInitialTerminalRecordsDefaultTerminalCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    expectEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/Users/example")
    #expect(store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD == nil)
  }

  @Test func testSplitTerminalInheritsLastFocusedTerminalEffectiveCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/repo", reportedCWD: "/repo/subdir"))

    let reserved = store.reservePlaceholderPaneIdentity()

    expectEqual(reserved.paneContent.terminalContext?.requestedCWD, "/repo/subdir")
    #expect(reserved.paneContent.terminalContext?.reportedCWD == nil)
  }

  @Test func testReportedTerminalCWDUpdatesEffectiveCWDForFutureSplits() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    #expect(store.recordTerminalReportedCWD("/repo/subdir", for: "pane-1"))

    expectEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/Users/example")
    expectEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.reportedCWD, "/repo/subdir")

    let reserved = store.reservePlaceholderPaneIdentity()

    expectEqual(reserved.paneContent.terminalContext?.requestedCWD, "/repo/subdir")
  }

  @Test func testSplitTerminalCanInheritExplicitSourcePaneCWDWhenFocusStateIsStale() {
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
    expectEqual(
      store.replacePaneContent("pane-1", with: sourcePane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1")
    )
    let staleFocusedPane = store.reservePlaceholderPaneIdentity()
    var staleFocusedPaneContent = staleFocusedPane.paneContent
    staleFocusedPaneContent.terminalContext = TerminalPaneContext(requestedCWD: "/repo/stale")
    _ = store.applyBonsplitLayoutSnapshot(
      terminalContextTwoPaneSnapshot(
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

    expectEqual(reserved.paneContent.terminalContext?.requestedCWD, "/repo/source")
  }

  @Test func testNewWorkspaceTabInheritsSelectedTabLastFocusedTerminalEffectiveCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/repo"))

    _ = store.createTab()

    expectEqual(store.selectedTabID, "tab-2")
    expectEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo")
  }

  @Test func testPaneRuntimeKeepsInheritedCWDWithoutFilesystemValidation() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/fallback"
    )
    store.replaceFocusedTerminalContext(.init(requestedCWD: "/missing/inherited/cwd"))

    _ = store.createTab()

    expectEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD,
      "/missing/inherited/cwd"
    )
  }

  @Test func testFallbackCWDResolutionIsRecordedAsDefaultTerminalCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/fallback"
    )

    expectEqual(
      store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/Users/fallback")
  }

  @Test func testReplaceExitedTerminalCreatesFreshTerminalWithRequestedCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    let result = store.replaceExitedTerminalWithFreshTerminal(
      paneContentID: "pane-1",
      requestedCWD: "/repo"
    )

    expectEqual(result, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "23F5F6EB-0EBD-5062-9F81-EF5279079E56"))
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    expectEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo")
    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "23F5F6EB-0EBD-5062-9F81-EF5279079E56")
    expectEqual(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID, "23F5F6EB-0EBD-5062-9F81-EF5279079E56")
  }

  @Test func testReplaceExitedTerminalRejectsNonTerminalPane() {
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

    expectEqual(result, .notTerminal("browser-pane"))
    expectEqual(store.selectedTab?.paneContents.first?.kind, .browser)
    #expect(store.selectedTab?.paneContents.first?.terminalContext == nil)
  }

  @Test func testReplaceExitedTerminalDerivesIDFromTheActualExitedPane() {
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

    expectEqual(result, .replaced(oldPaneContentID: "pane-2", newPaneContentID: "C31975FE-7EAD-5767-990F-8E950BC75EDA"))
    expectEqual(store.selectedTab?.paneContents.map(\.id), ["C31975FE-7EAD-5767-990F-8E950BC75EDA"])
    expectEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo")
  }

  @Test func testCreateTabDoesNotReuseFreshReplacementPaneID() {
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
    expectEqual(
      replacementResult, .replaced(oldPaneContentID: "pane-1", newPaneContentID: "23F5F6EB-0EBD-5062-9F81-EF5279079E56"))
    expectEqual(Set(paneIDs).count, paneIDs.count)
    expectEqual(store.selectedTabID, "tab-2")
    expectNotEqual(store.selectedTab?.paneContents.first?.id, "23F5F6EB-0EBD-5062-9F81-EF5279079E56")
  }

  @Test func testReplacePaneContentRejectsDuplicateIDFromAnotherTab() {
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

    expectEqual(result, .duplicatePaneContentID("pane-2"))
    expectEqual(store.tabs.flatMap { tab in tab.paneContents.map(\.id) }, ["pane-1", "pane-2"])
  }

  private func terminalContextTwoPaneSnapshot(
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
