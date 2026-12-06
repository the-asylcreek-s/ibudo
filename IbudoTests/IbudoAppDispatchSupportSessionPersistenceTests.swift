import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class IbudoAppDispatchSupportSessionPersistenceTests: XCTestCase {
  func testSidebarToggleDispatchesMutateSelectedWorkspaceAndSaveViewState() throws {
    let cases: [(label: String, actionID: String, panelMode: PanelModeID)] = [
      ("snippets sidebar", "workspace_tab.toggle_snippets_sidebar", .snippets),
      ("files sidebar", "workspace_tab.toggle_files_sidebar", .files),
      ("Git sidebar", "workspace_tab.toggle_git_sidebar", .git),
      ("Activity sidebar toggle", "workspace_tab.toggle_activity_sidebar", .activity),
      ("Activity sidebar reveal", "workspace_tab.show_activity_sidebar", .activity),
    ]

    for testCase in cases {
      try XCTContext.runActivity(named: testCase.label) { _ in
        let harness = try SessionPersistenceCoordinatorTests.harness()
        let baseStore = harness.runtime.selectedWorkspaceTabStore
        _ = harness.runtime.workspaceStore.createWorkspace(name: "Feature")
        let featureStore = harness.runtime.selectedWorkspaceTabStore
        let actionID = ActionID(testCase.actionID)

        let request = ActionRequest(id: actionID)
        let result = RuntimeLaunchBootstrap.dispatchWithTrace(
          request,
          context: harness.runtime.currentActionContext(focusedWindowID: "window-1"),
          runtime: harness.runtime.commandRoutingRuntime,
          source: "test"
        )
        observeRuntimePostDispatch(runtime: harness.runtime, request: request, result: result)
        harness.scheduler.runScheduled()

        XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: actionID)))
        XCTAssertEqual(baseStore.tabs.first?.sidebarState.activeMode, .files)
        XCTAssertEqual(baseStore.tabs.first?.sidebarState.isVisible, false)
        XCTAssertEqual(featureStore.selectedTab?.sidebarState.activeMode, testCase.panelMode)
        XCTAssertEqual(featureStore.selectedTab?.sidebarState.isVisible, true)

        let featureTabID = try XCTUnwrap(featureStore.selectedTab?.id.rawValue)
        let savedTab = try XCTUnwrap(try harness.savedViewState().tabs[featureTabID])
        XCTAssertEqual(savedTab.sidebar.activeMode, testCase.panelMode.rawValue)
        XCTAssertEqual(savedTab.sidebar.isVisible, true)
      }
    }
  }

  func testFilesSidebarDispatchHidesVisibleFilesPanelAndSavesViewState() throws {
    let harness = try SessionPersistenceCoordinatorTests.harness()
    let featureStore = harness.runtime.selectedWorkspaceTabStore

    for _ in 0..<2 {
      let request = ActionRequest(id: "workspace_tab.toggle_files_sidebar")
      let result = RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: harness.runtime.currentActionContext(focusedWindowID: "window-1"),
        runtime: harness.runtime.commandRoutingRuntime,
        source: "test"
      )
      observeRuntimePostDispatch(runtime: harness.runtime, request: request, result: result)
    }
    harness.scheduler.runScheduled()

    XCTAssertEqual(featureStore.selectedTab?.sidebarState.activeMode, .files)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.isVisible, false)

    let tabID = try XCTUnwrap(featureStore.selectedTab?.id.rawValue)
    let savedTab = try XCTUnwrap(try harness.savedViewState().tabs[tabID])
    XCTAssertEqual(savedTab.sidebar.activeMode, PanelModeID.files.rawValue)
    XCTAssertEqual(savedTab.sidebar.isVisible, false)
  }

  func testTerminalActionAvailabilityUsesSelectedWorkspaceContextOnly() throws {
    let harness = try SessionPersistenceCoordinatorTests.harness()
    let hiddenStore = harness.runtime.selectedWorkspaceTabStore
    _ = harness.runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = harness.runtime.selectedWorkspaceTabStore
    let selectedPane = try XCTUnwrap(selectedStore.selectedTab?.paneContents.first)
    let browserPane = PaneContentRecord(
      id: selectedPane.id,
      displayIndex: selectedPane.displayIndex,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    XCTAssertEqual(
      selectedStore.replacePaneContent(selectedPane.id, with: browserPane, in: "tab-2"),
      .replaced(oldPaneContentID: selectedPane.id, newPaneContentID: browserPane.id)
    )

    let hiddenContext = hiddenStore.actionContext(tabID: "tab-1", focusedWindowID: "window-1")
    let selectedContext = harness.runtime.currentActionContext(focusedWindowID: "window-1")
    let request = ActionRequest(id: "terminal.clear")

    XCTAssertNil(hiddenContext.keyboardOwnerPane)
    XCTAssertNil(selectedContext.keyboardOwnerPane)
    XCTAssertEqual(hiddenContext.commandDeliveryTargetPane?.kind, .terminal)
    XCTAssertEqual(selectedContext.commandDeliveryTargetPane?.kind, .browser)
    XCTAssertEqual(
      harness.runtime.actionDispatcher.availability(request, context: selectedContext),
      .unavailable(
        ActionUnavailable(
          reason: "No focused terminal pane is available.",
          diagnosticCode: "missing_terminal_pane"
        ))
    )
  }
}
