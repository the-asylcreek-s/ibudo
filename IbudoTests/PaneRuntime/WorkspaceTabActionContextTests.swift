import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import Ibudo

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

  func testActionContextIncludesWindowWorkspaceTabAndActivePanelMode() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    store.updateSidebarMode(.git, for: "tab-1")

    let context = store.actionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedWindowID, "window-1")
    XCTAssertEqual(context.workspaceTab?.id, "tab-1")
    XCTAssertEqual(context.workspaceTab?.title, "Tab 1")
    XCTAssertEqual(context.activePanelMode, .git)
    XCTAssertNil(context.focusedPane)
    XCTAssertNil(context.lastTerminalLikePane)
  }
}
