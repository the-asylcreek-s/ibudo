import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testPaneCloseAvailabilityIsUnavailableOnLastPane() throws {
    let runtime = try Self.runtime()
    let request = ActionRequest(id: "pane.close")
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let availability = runtime.actionDispatcher.availability(request, context: context)

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    )
  }

  func testPaneSplitRightActionDispatchesThroughRuntimeHandler() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = projection.selectedBonsplitSurface()

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "pane.split_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.count, 2)
  }

  func testPaneCloseLastPaneReturnsUnavailable() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = projection.selectedBonsplitSurface()

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    )
  }

  func testPaneFocusLeftReturnsUnavailableAtBoundaryAndKeepsFocus() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let firstPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    surface.controller.focusPane(firstPaneID)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "pane.focus_left"),
      context: context
    )
    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "No adjacent pane is available.",
          diagnosticCode: "pane_adjacent_target_missing"
        ))
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_left"),
      context: context
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No adjacent pane is available.",
          diagnosticCode: "pane_adjacent_target_missing"
        ))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-1")
  }

  func testPaneMoveRightPreservesPaneContentIDs() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let firstPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    surface.controller.focusPane(firstPaneID)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.move_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.move_right")))
    XCTAssertEqual(
      Set(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id) ?? []),
      Set(["pane-1", "pane-2"])
    )
  }

  func testPaneToggleMaximizeAvailabilityUsesRequestTargetWhenStoreSelectionDiffers() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let tabOneSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = tabOneSurface.performSplitRight(targetPaneContentID: "pane-1")

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")

    let request = ActionRequest(
      id: "pane.toggle_maximize",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
      ]
    )
    let context = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )

    XCTAssertEqual(runtime.actionDispatcher.availability(request, context: context), .available)
  }

  func testPaneToggleMaximizeAvailabilityRequiresMultipleLayoutSlots() throws {
    let (runtime, _) = try Self.runtimeWithSplitSurface()
    let moveResult = runtime.workspaceTabStore.movePaneContent("pane-2", to: "slot-1", in: "tab-1")
    XCTAssertEqual(moveResult, .moved(paneContentID: "pane-2", targetSlotID: "slot-1"))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.count, 2)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.layoutState.slotRecords.count, 1)

    let request = ActionRequest(
      id: "pane.toggle_maximize",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
      ]
    )
    let context = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )

    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Pane maximize is not available.",
          diagnosticCode: "pane_maximize_unavailable"
        )
      )
    )
  }

  func testPaneCloseAvailabilityUsesRequestTargetWhenStoreSelectionDiffers() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let tabOneSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = tabOneSurface.performSplitRight(targetPaneContentID: "pane-1")

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let request = ActionRequest(
      id: "pane.close",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
      ]
    )
    let context = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )

    XCTAssertEqual(runtime.actionDispatcher.availability(request, context: context), .available)
  }

  func testPaneCloseAvailabilityMissingRequestTabIsUnavailable() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let tabOneSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = tabOneSurface.performSplitRight(targetPaneContentID: "pane-1")

    let request = ActionRequest(
      id: "pane.close",
      payload: [
        "workspace_tab_id": .string("missing-tab"),
        "pane_id": .string("pane-1"),
      ]
    )
    let context = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )

    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.",
          diagnosticCode: "missing_workspace_tab"
        )
      )
    )
  }

  func testPaneCloseAvailabilityMissingRequestPaneIsUnavailable() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let tabOneSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = tabOneSurface.performSplitRight(targetPaneContentID: "pane-1")

    let request = ActionRequest(
      id: "pane.close",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("missing-pane"),
      ]
    )
    let context = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )

    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Pane was not found.",
          diagnosticCode: "pane_not_found"
        )
      )
    )
  }

  func testPaneRenameAndClearUpdateStoreAndPlaceholderTitle() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()

    let renameResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.rename",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "title": .string("  server  "),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(renameResult, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.first?.titleOverride, "server")
    let renamedTabID = try XCTUnwrap(
      surface.controller.allTabIds.first {
        surface.placeholderItem(for: $0)?.id == "pane-1"
      })
    XCTAssertEqual(surface.placeholderItem(for: renamedTabID)?.title, "server")

    let clearResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.clear_title",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(clearResult, .succeeded(ActionDispatchReceipt(actionID: "pane.clear_title")))
    XCTAssertNil(runtime.workspaceTabStore.selectedTab?.paneContents.first?.titleOverride)
    XCTAssertEqual(surface.placeholderItem(for: renamedTabID)?.title, "Terminal 1")
  }

  func testPaneRenameAndClearAfterProgramTitleUpdateVisibleTabAndRegistryPresentation() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let scheduler = TerminalMetadataTestScheduler()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      terminalMetadataScheduler: scheduler,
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

    let renameResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.rename",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "title": .string("server"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(renameResult, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
    XCTAssertEqual(surface.placeholderItem(for: tabID)?.title, "server")
    XCTAssertEqual(surface.controller.tab(tabID)?.title, "server")
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.titleSource,
      .userOverride
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride,
      true
    )

    let clearResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.clear_title",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(clearResult, .succeeded(ActionDispatchReceipt(actionID: "pane.clear_title")))
    XCTAssertEqual(surface.placeholderItem(for: tabID)?.title, "vim")
    XCTAssertEqual(surface.controller.tab(tabID)?.title, "vim")
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.titleSource,
      .program
    )
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.hasUserTitleOverride,
      false
    )
  }
}
