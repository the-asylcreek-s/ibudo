import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapProjectionTests: XCTestCase {
  func testAppManagedWorkspaceTabCreateRefreshesProjectionModel() throws {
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

    let result = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "main-window"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(projection.model.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
  }

  func testCommandPaletteRootSearchCreateTabRefreshesProjectionModel() throws {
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

    projection = WorkspaceTabActionContextProjection(workspaceTabStore: runtime.workspaceTabStore)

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

  func testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let scheduler = TerminalMetadataTestScheduler()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      terminalMetadataScheduler: scheduler,
      terminalMetadataProjectionInvalidationObserver: {
        projection?.refresh()
      },
      terminalMetadataVisiblePaneSync: { workspaceTabID, paneContent in
        projection?.bonsplitSurface(for: workspaceTabID)?.updatePaneContent(paneContent)
      }
    )
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection?.selectedBonsplitSurface())
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)

    adapter.emitMetadata("pane-1", .title("vim"))
    scheduler.run()

    XCTAssertEqual(projection?.model.tabs.first?.title, "vim")
    XCTAssertEqual(surface.placeholderItem(for: tabID)?.title, "vim")
    XCTAssertEqual(surface.controller.tab(tabID)?.title, "vim")
  }

  func testBonsplitAppliedLayoutSnapshotInvokesSessionLayoutCallback() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var layoutChangeCount = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      onSessionLayoutChanged: { layoutChangeCount += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))

    XCTAssertEqual(layoutChangeCount, 1)
  }

  func testSurfaceDirectFocusInvokesSessionFocusCallback() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var focusChangeCount = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      onSessionFocusChanged: { focusChangeCount += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    focusChangeCount = 0
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)

    XCTAssertEqual(focusChangeCount, 1)
  }

  func testSurfaceDirectCloseInvokesSessionLayoutCallback() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var layoutChangeCount = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      onSessionLayoutChanged: { layoutChangeCount += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    layoutChangeCount = 0
    let closingPaneID = try XCTUnwrap(surface.controller.allPaneIds.last)
    XCTAssertTrue(surface.splitTabBar(surface.controller, shouldClosePane: closingPaneID))

    XCTAssertEqual(layoutChangeCount, 1)
  }
}
