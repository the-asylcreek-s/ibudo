import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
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

  func testPaneSplitRightKeepsKeyboardOwnershipPendingWithoutAttachedTerminalHost() throws {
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
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "pane.split_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let createdPaneID = PaneContentID("pane-2")
    XCTAssertNotNil(surface.paneID(for: createdPaneID))
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, createdPaneID)
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
    XCTAssertNil(runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane)
  }

  func testPaneCloseLastPaneReturnsUnavailable() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(lastPaneExitPolicy: .newTerminal),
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

  func testPaneCloseAvailabilityIsAvailableForSolePaneInNonLastWorkspaceTabWhenPolicyClosesWorkspaceTab()
    throws
  {
    let adapter = PaneCloseWorkspaceTabTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(lastPaneExitPolicy: .closeWorkspaceTab),
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(availability, .available)
  }

  func testPaneCloseLastWorkspaceTabReturnsUnavailableWhenPolicyClosesWorkspaceTab() throws {
    let adapter = PaneCloseWorkspaceTabTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(lastPaneExitPolicy: .closeWorkspaceTab),
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = projection.selectedBonsplitSurface()

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    )
    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    )
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
  }

  func testPaneCloseLastPaneInNonLastWorkspaceTabClosesWorkspaceTab() throws {
    let adapter = PaneCloseWorkspaceTabTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(lastPaneExitPolicy: .closeWorkspaceTab),
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-2"])
    XCTAssertEqual(adapter.closeRequests.map(\.reason), [.userRequested])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2"])
  }

  func testPaneCloseWorkspaceTabReceiptRefreshesProjectionModel() throws {
    let adapter = PaneCloseWorkspaceTabTerminalAdapter()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(lastPaneExitPolicy: .closeWorkspaceTab),
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let observer = makeWorkspaceTabDispatchObserver { projection }
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = projection?.selectedBonsplitSurface()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    projection?.refresh()

    let request = ActionRequest(id: "pane.close")
    let result = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(projection?.model.tabs.map(\.id), ["tab-1", "tab-2"])
    observer(request, result)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(projection?.model.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")
  }

  func testPaneCloseLastPaneInNonLastWorkspaceTabRequiresConfirmationBeforeClosingTab() throws {
    let adapter = PaneCloseWorkspaceTabTerminalAdapter()
    adapter.closeResults["pane-2"] = .requiresConfirmation(
      Self.paneClosePrompt(id: "close-pane-2"))
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(lastPaneExitPolicy: .closeWorkspaceTab),
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let firstResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let retryResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      confirmation: .confirmed("close-pane-2")
    )

    XCTAssertEqual(firstResult, .requiresConfirmation(Self.paneClosePrompt(id: "close-pane-2")))
    XCTAssertEqual(
      retryResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested, .userConfirmed("close-pane-2")]
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2"])
  }

  func testPaneFocusLeftIsUnavailableAtBoundaryAndKeepsFocus() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let firstPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    surface.controller.focusPane(firstPaneID)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
          ]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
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
      ActionRequest(
        id: "pane.focus_left",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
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
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-1")
  }

  func testPaneFocusKeepsKeyboardOwnershipPendingWithoutAttachedTerminalHost() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let targetPaneID = PaneContentID("pane-2")
    XCTAssertNotNil(surface.paneID(for: targetPaneID))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string(targetPaneID.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, targetPaneID)
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
    XCTAssertNil(runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane)
  }

  func testPaneFocusUsesExplicitWorkspaceTabForCoordinatorPresentation() throws {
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
    let tabOneBonsplitPaneID = try XCTUnwrap(tabOneSurface.paneID(for: "pane-1"))
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(tabOneSurface.controller.keyboardFocusedPaneId, tabOneBonsplitPaneID)
  }

  func testWorkspaceTabSelectFocusesPaneUsingSelectedTabContext() throws {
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
    let tabOneBonsplitPaneID = try XCTUnwrap(tabOneSurface.paneID(for: "pane-1"))
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let staleContext = runtime.currentActionContext(focusedWindowID: "window-1")
    XCTAssertEqual(staleContext.workspaceTab?.id, "tab-2")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: staleContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-1")
    XCTAssertEqual(tabOneSurface.controller.keyboardFocusedPaneId, tabOneBonsplitPaneID)
  }

  func testPaneMoveRightPreservesPaneContentIDs() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let firstPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    surface.controller.focusPane(firstPaneID)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.move_right",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.move_right")))
    XCTAssertEqual(
      Set(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id) ?? []),
      Set(["pane-1", "pane-2"])
    )
  }

  func testPaneMoveRightClaimsMovedPaneKeyboardOwnershipThroughCoordinator() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    let firstPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    surface.controller.focusPane(firstPaneID)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.move_right",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let movedBonsplitPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.move_right")))
    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, movedBonsplitPaneID)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-1"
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

  func testPaneCopyIDCopiesTheTabMenuReferenceOfTheSelectedPane() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()
    surface.paneOwnerServerID = { "server-7" }
    var copied: [String] = []
    let registry = try ActionRegistry.builtIns(
      paneActions: .storeBacked(
        store: runtime.workspaceTabStore,
        surfaceForTab: { _ in surface },
        copyToPasteboard: { copied.append($0); return true }))
    let dispatcher = ActionDispatcher(registry: registry)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let selectedID = try XCTUnwrap(context.selectedOrCurrentPane?.id)

    XCTAssertEqual(
      dispatcher.dispatch(ActionRequest(id: "pane.copy_id"), context: context),
      .succeeded(ActionDispatchReceipt(actionID: "pane.copy_id")))
    XCTAssertEqual(copied, ["server-7/pane:\(selectedID.rawValue)"])
    XCTAssertEqual(copied, [surface.paneReference(for: selectedID)])
  }

  func testPaneCopyIDIsUnavailableWithoutAPane() throws {
    var copied: [String] = []
    let registry = try ActionRegistry.builtIns(
      paneActions: .storeBacked(
        store: WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab")),
        surfaceForTab: { _ in nil },
        copyToPasteboard: { copied.append($0); return true }))

    let result = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "pane.copy_id"), context: ActionContextSnapshot())

    guard case .unavailable = result else { return XCTFail("Expected unavailable, got \(result)") }
    XCTAssertTrue(copied.isEmpty)
  }

  func testPaneRenameMutatesSelectedWorkspaceOnly() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.rename",
        payload: [
          "workspace_tab_id": .string("tab-2"),
          "pane_id": .string("pane-2"),
          "title": .string("feature terminal"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
    XCTAssertNil(hiddenStore.tabs.first?.paneContents.first?.titleOverride)
    XCTAssertEqual(selectedStore.tabs.first?.paneContents.first?.titleOverride, "feature terminal")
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

  private static func paneClosePrompt(
    id: ActionConfirmationID
  ) -> ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: id,
      title: "Close Terminal?",
      message: "The terminal is still running.",
      destructive: true
    )
  }

  private static func configuration(
    lastPaneExitPolicy: TerminalLastPaneExitPolicy
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = lastPaneExitPolicy
    return ConfigurationBootstrapResult(
      config: config,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-runtime-pane-actions-config/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-runtime-pane-actions-config/keymap.toml")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }
}

@MainActor
private final class PaneCloseWorkspaceTabTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClosePreflightingAdapter, TerminalChildTerminatingAdapter
{
  private var hostViews: [PaneContentID: NSView] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private(set) var terminatedPaneContentIDs: [PaneContentID] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    if case .userConfirmed = reason {
      return .closed(paneContentID)
    }
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    if case .userConfirmed = reason {
      return .closed(paneContentID)
    }
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func terminateChild(_ paneContentID: PaneContentID) {
    terminatedPaneContentIDs.append(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}
