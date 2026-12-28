import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

final class AppChromeDescriptorTests: XCTestCase {
  func testClosedChipUsesLocalGreyOrRemoteConnectionStyle() throws {
    let color = try XCTUnwrap(RemoteServerColor(hex: "#3B82F6"))
    for status: WorkspaceSwitcherSection.Status in [
      .connected, .offline, .connecting, .loading, .unavailable(reason: "Unavailable"),
    ] {
      let remote = WorkspaceSwitcherSection(id: "mini", name: "Mini", status: status, color: color)
      let model = WorkspaceSwitcherModel(
        local: .init(id: "local", name: "This Mac", status: .connected), remotes: [remote],
        selectedItem: nil, selectedServerID: remote.id
      )
      XCTAssertEqual(model.chipStyle, status == .connected ? .filled(color) : .outlined(color))
    }
    XCTAssertEqual(WorkspaceSwitcherModel.placeholder.chipStyle, .local)
  }

  func testActivityRendersOnlyWhenRuntimeSelectsAndShowsIt() {
    XCTAssertTrue(
      RightSidebarPresentationState(activeMode: .activity, isVisible: true)
        .rendersActivityPanel(activeMode: .activity))
    XCTAssertFalse(
      RightSidebarPresentationState(activeMode: .activity, isVisible: false)
        .rendersActivityPanel(activeMode: .activity))
    XCTAssertFalse(
      RightSidebarPresentationState(activeMode: .files, isVisible: true)
        .rendersActivityPanel(activeMode: .activity))
  }

  @MainActor
  func testSidebarBookkeepingUsesPassiveContextWithoutReadingActionContext() {
    var activeReads = 0
    var passiveReads = 0
    let action = {
      activeReads += 1
      return ActionContextSnapshot()
    }
    let passive = {
      passiveReads += 1
      return ActionContextSnapshot(focusedWindowID: "observed")
    }
    let window = MainWindowView(
      currentActionContext: action, sidebarActionContext: passive,
      onWindowResolved: { _ in })
    let shell = AppShellView(
      currentActionContext: action, sidebarActionContext: window.sidebarActionContext)
    XCTAssertEqual(shell.sidebarActionContext().focusedWindowID, "observed")
    XCTAssertEqual(shell.sidebarActionContext().focusedWindowID, "observed")
    XCTAssertEqual(passiveReads, 2)
    XCTAssertEqual(activeReads, 0)
  }

  func testStatusBarActiveModeOnlyResolvesPresentedSidebarMode() {
    let modes = RightSidebarModeDescriptor.defaultModes

    XCTAssertNil(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .files, isVisible: false)
      )?.id
    )
    XCTAssertEqual(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .files, isVisible: true)
      )?.id,
      .files
    )
    XCTAssertNil(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .files, isVisible: false)
      )?.id
    )
    XCTAssertEqual(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .git, isVisible: true)
      )?.id,
      .git
    )
  }

  func testComposerModelDisablesSendWithoutTerminalTarget() {
    let state = AppShellComposerModel(
      projection: WorkspaceTabComposerProjection(
        workspaceTabID: "tab-1",
        composerDraft: ComposerDraft(bodyText: "draft"),
        presentation: ComposerPresentationState(isVisible: true),
        targetAvailability: .unavailable(.noTerminalLikeTarget)
      ))

    XCTAssertEqual(state.targetLabel, "No terminal target")
    XCTAssertEqual(state.targetDetail, "Focus a terminal or SSH pane to enable send.")
    XCTAssertFalse(state.canSend)
  }

  func testComposerFocusRequestTrackerDoesNotReplayConsumedNonce() {
    let tracker = ComposerFocusRequestTracker()

    XCTAssertTrue(
      tracker.shouldRequestFocus(workspaceTabID: "tab-1", isVisible: true, nonce: 1)
    )
    XCTAssertTrue(tracker.confirmFocus(workspaceTabID: "tab-1", nonce: 1, didFocus: true))
    XCTAssertFalse(
      tracker.shouldRequestFocus(workspaceTabID: "tab-1", isVisible: true, nonce: 1)
    )
    XCTAssertTrue(
      tracker.shouldRequestFocus(workspaceTabID: "tab-1", isVisible: true, nonce: 2)
    )
  }

  func testCloseDispatchEmitsWorkspaceTabCloseActionWithID() {
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true),
        WorkspaceTabStripItem(id: "tab-2", index: 2, title: "API", isSelected: false),
      ],
      selectedTabID: "tab-1"
    )
    var request: ActionRequest?

    _ = model.closeTab(
      "tab-2",
      dispatch: {
        request = $0
        return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
      })

    XCTAssertEqual(request?.id, "workspace_tab.close")
    if let request = request {
      XCTAssertEqual(request.payload["workspace_tab_id"], .string("tab-2"))
    } else {
      XCTFail("Expected close request")
    }
  }

  func testFloatingActionButtonBreaksOutOnlyWhatNeedsTheUser() {
    let sidebars: [PanelModeID] = [.files, .git, .ssh]
    func collapsed(attention: Int?, comments: Int, composerOpen: Bool, pinned: PanelModeID?)
      -> [FloatingActionItem]
    {
      FloatingActionItem.items(
        isExpanded: false, sidebars: sidebars, pinnedSidebar: pinned, attentionCount: attention,
        hasComposer: true, commentCount: comments, isComposerVisible: composerOpen)
    }

    XCTAssertEqual(
      collapsed(attention: 2, comments: 3, composerOpen: false, pinned: .git),
      [.bell, .composer, .sidebar(.git)])
    XCTAssertEqual(
      collapsed(attention: 0, comments: 3, composerOpen: true, pinned: .git), [.sidebar(.git)])
    XCTAssertEqual(collapsed(attention: nil, comments: 0, composerOpen: false, pinned: nil), [])
    // A pinned sidebar the workspace cannot show is left out rather than offered dead.
    XCTAssertEqual(collapsed(attention: 0, comments: 0, composerOpen: false, pinned: .ports), [])
    XCTAssertEqual(
      FloatingActionItem.items(
        isExpanded: false, sidebars: sidebars, pinnedSidebar: nil, attentionCount: 0,
        hasBellWords: true, hasComposer: true, commentCount: 0, isComposerVisible: false),
      [.bell])
  }

  func testExpandedFloatingActionButtonKeepsThePinnedSidebarBesideTheButton() {
    let items = FloatingActionItem.items(
      isExpanded: true, sidebars: [.files, .git, .ssh], pinnedSidebar: .ssh, attentionCount: 0,
      hasComposer: true, commentCount: 0, isComposerVisible: false)
    XCTAssertEqual(items, [.bell, .composer, .sidebar(.git), .sidebar(.files), .sidebar(.ssh)])
  }

  func testFloatingTabPillKeepsTheSelectedTabWhenTabsOverflow() {
    let tabs = (1...5).map { index in
      WorkspaceTabStripItem(
        id: WorkspaceTabID("tab-\(index)"), index: index, title: "Tab \(index)",
        isSelected: index == 5)
    }
    let visible = FloatingTabPill.visibleTabs(tabs, budget: 250, overflowWidth: 30) { _ in 100 }
    XCTAssertEqual(visible.map(\.index), [1, 5])
    let none = FloatingTabPill.visibleTabs(tabs, budget: 50, overflowWidth: 30) { _ in 100 }
    XCTAssertEqual(none.map(\.index), [5])
    let all = FloatingTabPill.visibleTabs(tabs, budget: 500, overflowWidth: 30) { _ in 100 }
    XCTAssertEqual(all.count, 5)
  }
}
