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
    guard case .created(let staleFocusedPaneID) = store.createLocalTerminalPane(in: "tab-1") else {
      Issue.record("Expected second pane")
      return
    }
    var staleFocusedPaneContent = store.selectedTab!.paneContents.first { $0.id == staleFocusedPaneID }!
    staleFocusedPaneContent.terminalContext = TerminalPaneContext(requestedCWD: "/repo/stale")
    _ = store.replacePaneContent(staleFocusedPaneID, with: staleFocusedPaneContent, in: "tab-1")
    _ = store.applyBonsplitLayoutSnapshot(
      terminalContextTwoPaneSnapshot(
        selectedSlotID: "slot-2",
        secondPaneID: staleFocusedPaneID
      )
    )
    _ = store.focusPaneContent(staleFocusedPaneID, in: "tab-1")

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
