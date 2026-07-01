import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoDebug

@MainActor
final class WorkspaceTabActionContextTests: XCTestCase {
  func testSelectedWorkspaceTabContextUsesCurrentTitleAndIndex() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    XCTAssertEqual(store.renameTab("tab-1", title: "API"), .renamed("tab-1"))

    let context = store.selectedWorkspaceTabContext()

    XCTAssertEqual(context?.id, "tab-1")
    XCTAssertEqual(context?.index, 1)
    XCTAssertEqual(context?.title, "API")
  }

  func testActionContextUsesFocusedPaneTerminalTitleWhileStripUsesStableTabTitle() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    XCTAssertTrue(store.recordTerminalProgramTitle("vim", for: "pane-1"))

    let explicitContext = store.workspaceTabContext(for: "tab-1")
    let selectedContext = store.selectedWorkspaceTabContext()
    let stripModel = store.workspaceTabStripModel()

    XCTAssertEqual(explicitContext?.title, "vim")
    XCTAssertEqual(selectedContext?.title, "vim")
    XCTAssertEqual(stripModel.tabs.first?.title, "Tab 1")
  }

  func testWorkspaceTabProjectionAPIsPreferTabOverrideOverFocusedPaneTerminalTitle() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    XCTAssertTrue(store.recordTerminalProgramTitle("vim", for: "pane-1"))
    XCTAssertEqual(store.renameTab("tab-1", title: "API"), .renamed("tab-1"))

    let explicitContext = store.workspaceTabContext(for: "tab-1")
    let selectedContext = store.selectedWorkspaceTabContext()
    let stripModel = store.workspaceTabStripModel()

    XCTAssertEqual(explicitContext?.title, "API")
    XCTAssertEqual(selectedContext?.title, "API")
    XCTAssertEqual(stripModel.tabs.first?.title, "API")
  }

  func testActionContextIncludesWindowWorkspaceTabAndActivePanelMode() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    store.showSidebarMode(.git, for: "tab-1")

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedWindowID, "window-1")
    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertEqual(context.workspaceTab?.title, "Terminal 1")
    XCTAssertEqual(context.activePanelMode, .git)
    XCTAssertEqual(context.focusedPane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
  }

  func testActionContextOmitsActivePanelModeWhenSidebarIsHidden() {
    let store = WorkspaceTabStore(
      restoredTabs: [
        Self.restoredTab(
          sidebarState: RightSidebarTabState(activeMode: .snippets, isVisible: false))
      ],
      selectedTabID: "tab-1"
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertNil(context.activePanelMode)
    XCTAssertNil(context.selectedPanelItemID)
  }

  func testActionContextIncludesSnippetsPanelModeWhenSidebarIsVisible() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    store.showSidebarMode(.snippets, for: "tab-1")

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.activePanelMode, .snippets)
    XCTAssertNil(context.selectedPanelItemID)
  }

  func testActionContextIncludesFocusedPaneAndLastTerminalLikePane() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedPane?.id, "pane-1")
    XCTAssertEqual(context.focusedPane?.index, 1)
    XCTAssertEqual(context.focusedPane?.kind, .terminal)
    XCTAssertEqual(context.focusedPane?.title, "Terminal 1")
    XCTAssertEqual(context.focusedPane?.localCWD, "/Users/example")
    XCTAssertNil(context.focusedPane?.remoteCWD)
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, "/Users/example")
    XCTAssertNil(context.lastTerminalLikePane?.remoteCWD)
  }

  func testActionContextUsesEffectiveCWDFromStoredTerminalContext() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    let pane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/repo", reportedCWD: "/repo/subdir"),
      fallbackTitle: "Terminal 1"
    )

    XCTAssertEqual(
      store.replacePaneContent("pane-1", with: pane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1")
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedPane?.localCWD, "/repo/subdir")
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, "/repo/subdir")
    XCTAssertNil(context.focusedPane?.remoteCWD)
    XCTAssertNil(context.lastTerminalLikePane?.remoteCWD)
  }

  func testFocusedFilePreviewContextDoesNotReplaceLastTerminalLikeCWD() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )

    XCTAssertEqual(
      store.createOrFocusLocalFilePreviewPane(
        location: try LocalFileLocation(path: "/repo/README.md")),
      .created("pane-2")
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedPane?.id, "pane-2")
    XCTAssertEqual(context.focusedPane?.kind, .filePreview)
    XCTAssertNil(context.focusedPane?.localCWD)
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, "/repo")
  }

  func testActionContextUsesNilLocalCWDForFocusedSSHTerminal() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let pane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
      fallbackTitle: "ssh prod"
    )

    XCTAssertEqual(
      store.replacePaneContent("pane-1", with: pane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1")
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedPane?.kind, .sshTerminal)
    XCTAssertNil(context.focusedPane?.localCWD)
    XCTAssertNil(context.focusedPane?.remoteCWD)
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
    XCTAssertNil(context.lastTerminalLikePane?.localCWD)
    XCTAssertNil(context.lastTerminalLikePane?.remoteCWD)
  }

  func testActionContextUsesSelectedTabFocusState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.selectTab("tab-1")

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertEqual(context.focusedPane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
  }

  func testActionContextForTabIDUsesRequestedTabFocusState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()

    let context = store.actionContext(tabID: "tab-1", focusedWindowID: "window-1")

    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertEqual(context.focusedPane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
  }

  func testActionContextOmitsLastTerminalLikePaneWhenRecordedPaneIsNoLongerTerminalLike() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let browserPane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .browser,
      fallbackTitle: "Browser 1"
    )

    XCTAssertEqual(
      store.replacePaneContent("pane-1", with: browserPane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1")
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedPane?.id, "pane-1")
    XCTAssertEqual(context.focusedPane?.kind, .browser)
    XCTAssertNil(context.lastTerminalLikePane)
  }

  private static func restoredTab(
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
        focusedPaneContentID: "pane-1",
        lastFocusedTerminalLikePaneContentID: "pane-1",
        focusHistory: ["pane-1"]
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
