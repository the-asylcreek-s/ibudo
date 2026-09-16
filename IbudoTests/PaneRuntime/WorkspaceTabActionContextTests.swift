import IbudoCommands
import IbudoCore
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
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
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-1")
    XCTAssertEqual(context.deliveryTargetPane?.id, "pane-1")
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

  func testActionContextIncludesSelectedPaneAndLastTerminalLikePane() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-1")
    XCTAssertEqual(context.selectedPane?.index, 1)
    XCTAssertEqual(context.selectedPane?.kind, .terminal)
    XCTAssertEqual(context.selectedPane?.title, "Terminal 1")
    XCTAssertEqual(context.selectedPane?.localCWD, "/Users/example")
    XCTAssertNil(context.selectedPane?.remoteCWD)
    XCTAssertEqual(context.deliveryTargetPane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, "/Users/example")
    XCTAssertNil(context.lastTerminalLikePane?.remoteCWD)
  }

  func testActionContextUsesResolverDerivedSelectedPaneCWD() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example"
    )
    var providers = TerminalContextProviderStore()
    providers.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-1"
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

    let context = store.actionContext(
      focusedWindowID: "window-1",
      workspace: WorkspaceActionContext(id: "workspace-1", index: 1, name: "Main"),
      terminalContextProviders: providers.snapshot()
    )

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.localCWD, "/nvim")
    XCTAssertEqual(context.selectedPane?.resolvedTerminalContext?.cwdSource, .nvimPlugin)
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, "/nvim")
    XCTAssertEqual(context.lastTerminalLikePane?.resolvedTerminalContext?.cwdSource, .nvimPlugin)
    XCTAssertNil(context.selectedPane?.remoteCWD)
    XCTAssertNil(context.lastTerminalLikePane?.remoteCWD)
  }

  func testSelectedFilePreviewContextKeepsResolverDerivedLastTerminalLikeCWD() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )
    let now = Date()
    var providers = TerminalContextProviderStore()
    providers.recordTmuxProvider(
      TmuxTerminalContextProviderSnapshot(
        status: .available,
        activePaneCWD: "/tmux",
        lastSeenAt: now,
        staleAfter: now.addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    XCTAssertEqual(
      store.createOrFocusLocalFilePreviewPane(
        location: try LocalFileLocation(path: "/repo/README.md")),
      .created("pane-2")
    )

    let context = store.actionContext(
      focusedWindowID: "window-1",
      workspace: WorkspaceActionContext(id: "workspace-1", index: 1, name: "Main"),
      terminalContextProviders: providers.snapshot()
    )

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-2")
    XCTAssertEqual(context.selectedPane?.kind, .filePreview)
    XCTAssertNil(context.selectedPane?.localCWD)
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.localCWD, "/tmux")
    XCTAssertEqual(
      context.lastTerminalLikePane?.resolvedTerminalContext?.cwdSource, .tmuxActivePane)
  }

  func testActionContextUsesResolverDerivedRemoteCWDForSelectedSSHTerminal() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let remote = RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
    let pane = PaneContentRecord(
      id: "pane-1",
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
        reportedRemoteCWD: remote
      ),
      fallbackTitle: "ssh prod"
    )

    XCTAssertEqual(
      store.replacePaneContent("pane-1", with: pane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-1", newPaneContentID: "pane-1")
    )

    let context = store.actionContext(
      focusedWindowID: "window-1",
      workspace: WorkspaceActionContext(id: "workspace-1", index: 1, name: "Main")
    )

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.kind, .sshTerminal)
    XCTAssertNil(context.selectedPane?.localCWD)
    XCTAssertEqual(context.selectedPane?.remoteCWD, "/srv/app")
    XCTAssertEqual(context.selectedPane?.resolvedTerminalContext?.remoteCWD, remote)
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
    XCTAssertNil(context.lastTerminalLikePane?.localCWD)
    XCTAssertEqual(context.lastTerminalLikePane?.remoteCWD, "/srv/app")
    XCTAssertEqual(context.lastTerminalLikePane?.resolvedTerminalContext?.remoteCWD, remote)
  }

  func testActionContextUsesSelectedTabFocusState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.selectTab("tab-1")

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
  }

  func testActionContextForTabIDUsesRequestedTabFocusState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()

    let context = store.actionContext(tabID: "tab-1", focusedWindowID: "window-1")

    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-1")
    XCTAssertEqual(context.deliveryTargetPane?.id, "pane-1")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-1")
  }

  func testProjectionActionContextForTabIDUsesOwningWorkspaceContext() {
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    XCTAssertEqual(workspaceStore.createWorkspace(name: "Feature"), .created("workspace-1"))
    let featureTabID = workspaceStore.selectedTabStore.selectedTabID
    XCTAssertEqual(
      workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID), .selected("base"))
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { workspaceStore.selectedTabStore },
      tabStoreForTab: { workspaceStore.workspace(containingTabID: $0)?.tabStore },
      selectedWorkspaceContext: {
        workspaceStore.selectedWorkspaceActionContext()
      },
      workspaceContextForTabID: { tabID in
        workspaceStore.workspaceActionContext(containingTabID: tabID)
      }
    )

    let context = projection.actionContext(tabID: featureTabID, focusedWindowID: "window-1")

    XCTAssertEqual(context.workspace?.id, "workspace-1")
    XCTAssertEqual(context.workspace?.index, 2)
    XCTAssertEqual(context.workspace?.name, "Feature")
    XCTAssertEqual(context.workspaceTab?.id, featureTabID)
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.resolvedTerminalContext?.workspaceID, "workspace-1")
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

    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-1")
    XCTAssertEqual(context.selectedPane?.kind, .browser)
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
        selectedPaneContentID: "pane-1",
        lastFocusedTerminalLikePaneContentID: "pane-1",
        focusHistory: ["pane-1"]
      ),
      createdAt: now,
      updatedAt: now
    )
  }
}
