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
    XCTAssertTrue(RightSidebarPresentationState(activeMode: .activity, isVisible: true)
      .rendersActivityPanel(activeMode: .activity))
    XCTAssertFalse(RightSidebarPresentationState(activeMode: .activity, isVisible: false)
      .rendersActivityPanel(activeMode: .activity))
    XCTAssertFalse(RightSidebarPresentationState(activeMode: .files, isVisible: true)
      .rendersActivityPanel(activeMode: .activity))
  }

  @MainActor
  func testSidebarBookkeepingUsesPassiveContextWithoutReadingActionContext() {
    var activeReads = 0
    var passiveReads = 0
    let action = { activeReads += 1; return ActionContextSnapshot() }
    let passive = { passiveReads += 1; return ActionContextSnapshot(focusedWindowID: "observed") }
    let window = MainWindowView(currentActionContext: action, sidebarActionContext: passive,
      onWindowResolved: { _ in })
    let shell = AppShellView(currentActionContext: action, sidebarActionContext: window.sidebarActionContext)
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

  func testWorkspaceTabCloseChromeShowsOnlyWhenHoveredAndClosable() {
    XCTAssertEqual(
      WorkspaceTabCloseChromeDescriptor(isHovered: false, isOnlyTab: false),
      WorkspaceTabCloseChromeDescriptor(
        reservesSlot: true,
        showsSymbol: false
      )
    )

    XCTAssertEqual(
      WorkspaceTabCloseChromeDescriptor(isHovered: true, isOnlyTab: false),
      WorkspaceTabCloseChromeDescriptor(
        reservesSlot: true,
        showsSymbol: true
      )
    )
  }

  func testWorkspaceTabCloseChromeDisablesLastTabClose() {
    XCTAssertEqual(
      WorkspaceTabCloseChromeDescriptor(isHovered: true, isOnlyTab: true),
      WorkspaceTabCloseChromeDescriptor(
        reservesSlot: false,
        showsSymbol: false
      )
    )
  }
}
