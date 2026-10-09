import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

final class AppChromeDescriptorTests: XCTestCase {
  func testShellRegionsKeepAppShellOrder() {
    XCTAssertEqual(
      ShellRegionDescriptor.defaultRegions.map(\.id),
      [
        .workspaceTabStrip,
        .paneCanvas,
        .rightSidebar,
        .composerDrawer,
        .statusBar,
      ]
    )
    XCTAssertEqual(
      ShellRegionDescriptor.defaultRegions.map(\.label),
      [
        "Workspace Tabs",
        "Pane Canvas",
        "Right Sidebar",
        "Composer",
        "Status Bar",
      ]
    )
  }

  func testRightSidebarModesKeepStableOrderAndDefault() {
    XCTAssertEqual(RightSidebarModeDescriptor.defaultMode.id, .files)
    XCTAssertEqual(
      RightSidebarModeDescriptor.defaultModes.map(\.id),
      [.files, .git, .snippets, .ports, .activity, .ssh]
    )
    XCTAssertEqual(
      RightSidebarModeDescriptor.defaultModes.map(\.label),
      ["Files", "Git", "Snippets", "Ports", "Activity", "SSH"]
    )
  }

  func testRightSidebarModesDeclareContextStrategies() {
    let strategies = Dictionary(
      uniqueKeysWithValues: RightSidebarModeDescriptor.defaultModes.map {
        ($0.id, $0.contextStrategy)
      }
    )

    XCTAssertEqual(strategies[.files], .terminalLike)
    XCTAssertEqual(strategies[.git], .terminalLike)
    XCTAssertEqual(strategies[.snippets], .appGlobal)
    XCTAssertEqual(strategies[.ports], .localMachine)
    XCTAssertEqual(strategies[.activity], .appGlobal)
    XCTAssertEqual(strategies[.ssh], .appGlobal)
  }

  func testOnlyToggleBackedSidebarModesCloseWhenReselected() {
    let modes = RightSidebarModeDescriptor.defaultModes

    XCTAssertEqual(
      modes.filter(\.closesWhenReselected).map(\.id),
      [.files, .git, .snippets, .ports, .ssh]
    )
  }

  func testActivityLocalSelectionRendersWhenRuntimeSidebarIsHiddenOrShowsAnotherMode() throws {
    for runtimeVisible in [false, true] {
      let runtime = RightSidebarPresentationState(activeMode: .files, isVisible: runtimeVisible)
      // The heartbeat selects Activity locally without dispatching a runtime sidebar toggle.
      let presented = try XCTUnwrap(runtime.presentedMode(localMode: .activity, localInspectorPresented: true))
      XCTAssertEqual(presented, .activity)
      XCTAssertTrue(runtime.isInspectorPresented(localInspectorPresented: true, localMode: .activity))
      XCTAssertTrue(runtime.rendersActivityPanel(activeMode: presented, isInspectorPresented: true))
      XCTAssertFalse(runtime.rendersActivityPanel(activeMode: presented, isInspectorPresented: false))
      XCTAssertFalse(runtime.rendersActivityPanel(activeMode: .files, isInspectorPresented: true))
      XCTAssertFalse(runtime.rendersActivityPanel(activeMode: .ports, isInspectorPresented: true))
    }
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

  func testRightSidebarWidthBoundsAreDesktopSized() {
    let files = RightSidebarModeDescriptor.defaultMode

    XCTAssertEqual(files.minimumWidth, 240)
    XCTAssertEqual(files.defaultWidth, 300)
    XCTAssertEqual(files.maximumWidth, 380)
    XCTAssertLessThanOrEqual(files.minimumWidth, files.defaultWidth)
    XCTAssertLessThanOrEqual(files.defaultWidth, files.maximumWidth)
  }

  func testStatusBarActiveModeOnlyResolvesPresentedSidebarMode() {
    let modes = RightSidebarModeDescriptor.defaultModes

    XCTAssertNil(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .files, isVisible: false),
        localMode: .files,
        localInspectorPresented: false
      )?.id
    )
    XCTAssertEqual(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .files, isVisible: true),
        localMode: .files,
        localInspectorPresented: false
      )?.id,
      .files
    )
    XCTAssertNil(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .files, isVisible: false),
        localMode: .git,
        localInspectorPresented: true
      )?.id
    )
    XCTAssertEqual(
      modes.statusBarActiveMode(
        sidebarPresentation: RightSidebarPresentationState(activeMode: .git, isVisible: true),
        localMode: .git,
        localInspectorPresented: true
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
