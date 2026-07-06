import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShellRightSidebarFocusRestorerTests: XCTestCase {
  func testCloseRestoresPaneThroughCoordinatorWhenAvailable() {
    var coordinatorRequests: [(PaneContentID, ActionContextSnapshot)] = []
    var fallbackRequests: [ActionRequest] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, context in
        coordinatorRequests.append((paneID, context))
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: coordinator,
      dispatchWorkspaceTabAction: { request in
        fallbackRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(tabID: "tab-1", paneID: "pane-1"),
      currentContext: Self.context(tabID: "tab-1", paneID: "pane-2")
    )

    XCTAssertEqual(coordinatorRequests.map(\.0.rawValue), ["pane-1"])
    XCTAssertEqual(coordinatorRequests.first?.1.workspaceTab?.id.rawValue, "tab-1")
    XCTAssertTrue(fallbackRequests.isEmpty)
  }

  func testCloseFallsBackToPaneFocusDispatchWithoutCoordinator() {
    var fallbackRequests: [ActionRequest] = []
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: nil,
      dispatchWorkspaceTabAction: { request in
        fallbackRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(tabID: "tab-1", paneID: "pane-1"),
      currentContext: Self.context(tabID: "tab-1", paneID: "pane-2")
    )

    XCTAssertEqual(fallbackRequests.map(\.id), ["pane.focus"])
    XCTAssertEqual(fallbackRequests.first?.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(fallbackRequests.first?.payload["pane_id"], .string("pane-1"))
  }

  func testCloseSkipsRestoreWhenTabChanged() {
    var coordinatorRequests: [PaneContentID] = []
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        coordinatorRequests.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    let restorer = AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: coordinator,
      dispatchWorkspaceTabAction: { _ in
        XCTFail("Unexpected fallback dispatch")
        return .unavailable(
          ActionUnavailable(reason: "unexpected", diagnosticCode: "unexpected_dispatch")
        )
      }
    )

    restorer.restorePaneFocusAfterSidebarClose(
      openedContext: Self.context(tabID: "tab-1", paneID: "pane-1"),
      currentContext: Self.context(tabID: "tab-2", paneID: "pane-2")
    )

    XCTAssertTrue(coordinatorRequests.isEmpty)
  }

  private static func context(tabID: WorkspaceTabID, paneID: PaneContentID)
    -> ActionContextSnapshot
  {
    ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: tabID, index: 0, title: "Tab"),
      focusedPane: PaneActionContext(
        id: paneID,
        index: 0,
        kind: .terminal,
        title: "Pane"
      )
    )
  }
}
