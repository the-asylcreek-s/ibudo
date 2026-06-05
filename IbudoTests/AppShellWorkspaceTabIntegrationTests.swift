import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import Ibudo
@testable import IbudoAppShell

@MainActor
final class AppShellWorkspaceTabIntegrationTests: XCTestCase {
  func testWorkspaceTabStripModelProjectionRendersTabTitlesAndSelection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    _ = store.createTab()
    XCTAssertEqual(store.renameTab("tab-2", title: "API"), .renamed("tab-2"))

    let model = store.workspaceTabStripModel()

    XCTAssertEqual(model.tabs.map(\.title), ["Tab 1", "API"])
    XCTAssertEqual(model.selectedTabID, "tab-2")
  }

  func testCreateDispatchEmitsWorkspaceTabCreateAction() {
    let model = WorkspaceTabStripModel.placeholder
    var requests: [ActionRequest] = []

    _ = model.createTab {
      requests.append($0)
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    }

    XCTAssertEqual(
      requests,
      [ActionRequest(id: "workspace_tab.create")]
    )
  }

  func testSelectDispatchEmitsWorkspaceTabSelectActionWithID() {
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true),
        WorkspaceTabStripItem(id: "tab-2", index: 2, title: "API", isSelected: false),
      ],
      selectedTabID: "tab-1"
    )
    var request: ActionRequest?

    _ = model.selectTab(
      "tab-1",
      dispatch: {
        request = $0
        return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
      })

    XCTAssertEqual(request?.id, "workspace_tab.select")
    XCTAssertEqual(request?.payload["workspace_tab_id"], .string("tab-1"))
  }

  func testWorkspaceTabProjectionRefreshesAfterStoreBackedTabMutations() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection.model.tabs.count, 2)

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(
        id: "workspace_tab.rename",
        payload: ["workspace_tab_id": .string("tab-2"), "title": .string("API")]
      ),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.tabs.last?.title, "API")

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-1")]),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.selectedTabID, "tab-1")

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.tabs.map(\.id), ["tab-1"])
  }

  func testCommandPaletteWorkspaceTabCreateRefreshesProjectionModel() throws {
    let database = try StorageTestFixture.migratedDatabase()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in
        if request.id.rawValue.hasPrefix("workspace_tab.") {
          projection?.refresh()
        }
      },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )

    runtime.commandPaletteController.open(
      context: ActionContextSnapshot(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("workspace_tab.create")

    guard
      let createIndex = runtime.commandPaletteController.flatRows.firstIndex(
        where: { $0.primaryAction.actionID == "workspace_tab.create" }
      )
    else {
      return XCTFail("Expected workspace_tab.create in command palette results")
    }
    runtime.commandPaletteController.moveSelection(createIndex)
    runtime.commandPaletteController.runSelected()

    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.model.tabs.count, 2)
  }
}
