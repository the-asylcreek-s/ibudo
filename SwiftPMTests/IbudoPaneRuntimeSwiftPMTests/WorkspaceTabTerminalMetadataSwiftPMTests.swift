import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

@MainActor
struct WorkspaceTabTerminalMetadataSwiftPMTests {
  @Test func terminalPaneEffectiveTitleUsesOverrideProgramThenFallback() {
    let programPane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo",
        titleMetadata: TerminalTitleMetadata(programTitle: "vim")
      ),
      fallbackTitle: "Terminal 1"
    )
    let overridePane = PaneContentRecord(
      id: "pane-2",
      displayIndex: 2,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo",
        titleMetadata: TerminalTitleMetadata(programTitle: "vim")
      ),
      titleOverride: "server",
      fallbackTitle: "Terminal 2"
    )
    let fallbackPane = PaneContentRecord(
      id: "pane-3",
      displayIndex: 3,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
      fallbackTitle: "Terminal 3"
    )

    expectEqual(programPane.effectiveTitle, "vim")
    expectEqual(overridePane.effectiveTitle, "server")
    expectEqual(fallbackPane.effectiveTitle, "Terminal 3")
  }

  @Test func workspaceTabVisibleTitleStaysStableWithoutTabOverride() {
    let terminalPane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo",
        titleMetadata: TerminalTitleMetadata(programTitle: "vim")
      ),
      fallbackTitle: "Terminal 1"
    )
    let browserPane = PaneContentRecord(
      id: "pane-2",
      displayIndex: 2,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "pane-1", now: Date()),
      paneContents: [terminalPane, browserPane],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1"),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    expectEqual(terminalPane.effectiveTitle, "vim")
    expectEqual(tab.effectiveTitle, "Tab 1")
  }

  @Test func workspaceTabVisibleTitleKeepsUserOverrideAheadOfFocusedPaneTitle() {
    let terminalPane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo",
        titleMetadata: TerminalTitleMetadata(programTitle: "vim")
      ),
      fallbackTitle: "Terminal 1"
    )
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      userTitleOverride: "API",
      fallbackTitle: "Tab 1",
      layoutState: .initial(slotID: "slot-1", paneContentID: "pane-1", now: Date()),
      paneContents: [terminalPane],
      focusState: WorkspaceTabFocusState(selectedPaneContentID: "pane-1"),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )

    expectEqual(terminalPane.effectiveTitle, "vim")
    expectEqual(tab.effectiveTitle, "API")
  }

  @Test func storeRecordsProgramTitleWithoutOverwritingUserOverride() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )

    var tab = store.tabs[0]
    tab.paneContents[0].titleOverride = "server"
    store.installRestoredTabs([tab], savedTerminalDirectories: [:], savedWorkspaceTabTitles: [:])
    #expect(
      store.recordTerminalProgramTitle(
        "vim",
        for: "pane-1",
        acceptedAt: Date(timeIntervalSince1970: 10)
      ))

    let pane = store.tabs[0].paneContents[0]
    expectEqual(pane.effectiveTitle, "server")
    expectEqual(pane.terminalContext?.titleMetadata.programTitle, "vim")
    expectEqual(pane.terminalContext?.titleMetadata.lastReportedTitle, "vim")
    expectEqual(pane.terminalContext?.titleMetadata.lastAcceptedAt, Date(timeIntervalSince1970: 10))

    tab = store.tabs[0]
    tab.paneContents[0].titleOverride = nil
    store.installRestoredTabs([tab], savedTerminalDirectories: [:], savedWorkspaceTabTitles: [:])
    expectEqual(store.tabs[0].paneContents[0].effectiveTitle, "vim")
  }

  @Test func terminalMetadataSnapshotIncludesCurrentCWDAndTitle() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )

    #expect(store.recordTerminalReportedCWD("/repo/app", for: "pane-1"))
    #expect(store.recordTerminalProgramTitle("zsh", for: "pane-1"))
    #expect(store.recordTerminalShellIntegrationStatus(.injected, for: "pane-1"))

    let snapshot = store.terminalMetadataSnapshot(for: "pane-1")

    expectEqual(snapshot?.requestedCWD, "/repo")
    expectEqual(snapshot?.reportedCWD, "/repo/app")
    expectEqual(snapshot?.effectiveCWD, "/repo/app")
    expectEqual(snapshot?.titleMetadata.programTitle, "zsh")
    expectEqual(snapshot?.titleSource, .program)
    expectEqual(snapshot?.shellIntegrationStatus, .injected)
  }

  @Test func terminalPaneLocationFocusRequiresSelectedWorkspaceTab() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )
    _ = store.createTab()

    let firstTabLocation = store.terminalPaneLocation(for: "pane-1")
    let selectedTabLocation = store.terminalPaneLocation(for: "pane-2")

    expectEqual(firstTabLocation?.workspaceTabID, "tab-1")
    expectEqual(firstTabLocation?.paneContentID, "pane-1")
    expectEqual(firstTabLocation?.isSelected, false)
    expectEqual(selectedTabLocation?.workspaceTabID, "tab-2")
    expectEqual(selectedTabLocation?.paneContentID, "pane-2")
    expectEqual(selectedTabLocation?.isSelected, true)
  }

  @Test func newPaneAndNewTabInheritAcceptedEffectiveCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )

    #expect(store.recordTerminalReportedCWD("/repo/app", for: "pane-1"))

    let reservedPane = store.reservePlaceholderPaneIdentity()
    _ = store.createTab()

    expectEqual(reservedPane.paneContent.terminalContext?.requestedCWD, "/repo/app")
    expectEqual(store.selectedTab?.paneContents.first?.terminalContext?.requestedCWD, "/repo/app")
  }
}
