import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import Ibudo
@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapTests: XCTestCase {
  func testCommandPaletteMenuPlacementBelongsToViewMenu() {
    XCTAssertEqual(IbudoCommandMenuDescriptor.commandPaletteMenu, .view)
  }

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

  func testRuntimeRetainsRuntimeTraceRecorder() throws {
    let database = try Self.migratedDatabase()
    let traceRecorder = RuntimeTraceRecorder(lineSink: { _ in })

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: traceRecorder
    )

    XCTAssertTrue(runtime.runtimeTraceRecorder === traceRecorder)
  }

  func testRuntimeRetainsPostDispatchObserver() throws {
    let database = try Self.migratedDatabase()
    var observedRequestID: ActionID?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in
        observedRequestID = request.id
      }
    )

    let request = ActionRequest(id: "workspace_tab.next")
    runtime.postDispatchObserver?(request, .succeeded(ActionDispatchReceipt(actionID: request.id)))

    XCTAssertEqual(observedRequestID, "workspace_tab.next")
  }

  func testRuntimeCreatesPaletteControllerAndUsageStore() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    XCTAssertNotNil(runtime.commandPaletteController)
    XCTAssertNotNil(runtime.commandUsageStore)
  }

  func testRuntimeRetainsWorkspaceTabStoreAndDispatchesWorkspaceTabActions() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.workspaceTabStore.actionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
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

  func testPaneSplitRightDispatchEmitsOperationSpan() throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.split_right"),
      context: context
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))

    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.split_right")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "pane.split_right")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane_content.id"] as? String, "pane-1")
  }

  func testPaneOperationTraceUsesTargetPaneKindWhenTargetDiffersFromFocus() throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()
    let browserPane = PaneContentRecord(
      id: "pane-2",
      displayIndex: 2,
      kind: .browser,
      fallbackTitle: "Browser 2"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent("pane-2", with: browserPane, in: "tab-1"),
      .replaced(oldPaneContentID: "pane-2", newPaneContentID: "pane-2")
    )
    _ = runtime.workspaceTabStore.focusPaneContent("pane-1", in: "tab-1")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.rename",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "title": .string("browser"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))

    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.rename")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-2")
    XCTAssertEqual(attributes["pane.kind"] as? String, "browser")
  }

  func testMissingRequestPaneTraceDoesNotUseFocusedPaneKind() throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.close",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("missing-pane"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Pane was not found.",
          diagnosticCode: "pane_not_found"
        )
      )
    )

    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.failed")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["pane.id"] as? String, "missing-pane")
    XCTAssertNil(attributes["pane.kind"])
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "pane_not_found")
  }

  func testPaneRenameDispatchEmitsOperationSpan() throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()

    let result = runtime.actionDispatcher.dispatch(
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

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))

    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.rename")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "pane.rename")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane_content.id"] as? String, "pane-1")
  }

  func testPaneCloseLastPaneDispatchEmitsFailureSpan() throws {
    let (runtime, _, lines) = try Self.runtimeWithSurfaceWithLines()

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

    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.failed")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(attributes["action.id"] as? String, "pane.close")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane_content.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "last_pane_rejected")
  }

  func testWorkspaceTabNextDispatchEmitsNavigationSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.operation.navigate"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "workspace_tab.next")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
  }

  func testWorkspaceTabNextAndPreviousWrapAtBoundaries() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let nextRequest = ActionRequest(id: "workspace_tab.next")
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let nextAvailability = runtime.actionDispatcher.availability(
      nextRequest,
      context: context
    )
    let nextResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let previousRequest = ActionRequest(id: "workspace_tab.previous")
    let previousAvailability = runtime.actionDispatcher.availability(
      previousRequest,
      context: context
    )
    let previousResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.previous"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(nextAvailability, .available)
    XCTAssertEqual(nextResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    XCTAssertEqual(previousAvailability, .available)
    XCTAssertEqual(
      previousResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.previous"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }

  func testWorkspaceTabPreviousUsesContextTabWhenStoreSelectionIsStale() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let firstTabContext = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.previous"),
      context: firstTabContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.previous")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")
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

  func testPaneToggleMaximizeKeepsStoreAndSurfaceInSync() throws {
    let (runtime, surface) = try Self.runtimeWithSplitSurface()

    let maximizeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      maximizeResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID, "pane-1")
    XCTAssertTrue(surface.controller.isSplitZoomed)

    let restoreResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.toggle_maximize",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      restoreResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    XCTAssertNil(runtime.workspaceTabStore.selectedTab?.maximizedPaneContentID)
    XCTAssertFalse(surface.controller.isSplitZoomed)
  }

  func testRequiredPayloadPaneActionsDispatchThroughSurfaceMethods() throws {
    let reorderRuntime = try Self.runtimeWithSplitSurface().runtime
    let reorderResult = reorderRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.reorder_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_index": .number(0),
        ]
      ),
      context: reorderRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      reorderResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.reorder_in_slot"))
    )

    let moveToSlotRuntime = try Self.runtimeWithSplitSurface().runtime
    let moveToSlotResult = moveToSlotRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.move_to_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "target_slot_id": .string("slot-2"),
        ]
      ),
      context: moveToSlotRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      moveToSlotResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.move_to_slot"))
    )

    let splitWithPaneRuntime = try Self.runtimeWithSplitSurface().runtime
    let splitWithPaneResult = splitWithPaneRuntime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_slot_id": .string("slot-1"),
          "edge": .string("right"),
        ]
      ),
      context: splitWithPaneRuntime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(
      splitWithPaneResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_with_pane"))
    )
  }

  func testRuntimeKeepsWorkspaceTabLifecycleRecorderStronglyForTabMutations() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.workspaceTabStore.createTab()

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.lifecycle.create"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-2")
  }

  func testRuntimeWorkspaceTabRecorderEmitsPaneLayoutSpans() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let recorder = try XCTUnwrap(
      runtime.workspaceTabLifecycleRecorder as? PaneLayoutLifecycleRecording
    )

    recorder.recordSplitRight(
      tabID: "tab-1",
      sourceSlotID: "slot-1",
      createdSlotID: "slot-2",
      createdPaneContentID: "pane-2",
      splitID: "split-1"
    )
    recorder.recordReconcile(tabID: "tab-1", selectedSlotID: "slot-2", slotCount: 2)
    recorder.recordValidationFailed(
      tabID: "tab-1",
      selectedSlotID: "slot-2",
      slotCount: 2,
      reason: "invalid_layout"
    )

    let split = try Self.parseTraceObject(from: lines.lines, named: "pane_layout.split_right")
    let reconcile = try Self.parseTraceObject(from: lines.lines, named: "pane_layout.reconcile")
    let failure = try Self.parseTraceObject(
      from: lines.lines,
      named: "pane_layout.validation_failed"
    )

    XCTAssertEqual(split["status"] as? String, "succeeded")
    XCTAssertEqual(reconcile["status"] as? String, "succeeded")
    XCTAssertEqual(failure["status"] as? String, "failed")

    let splitAttributes = try XCTUnwrap(split["attributes"] as? [String: Any])
    XCTAssertEqual(splitAttributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(splitAttributes["pane_layout.source_slot_id"] as? String, "slot-1")
    XCTAssertEqual(splitAttributes["pane_layout.created_slot_id"] as? String, "slot-2")
    XCTAssertEqual(splitAttributes["pane_layout.created_pane_content_id"] as? String, "pane-2")
    XCTAssertEqual(splitAttributes["pane_layout.split_id"] as? String, "split-1")

    let reconcileAttributes = try XCTUnwrap(reconcile["attributes"] as? [String: Any])
    XCTAssertEqual(reconcileAttributes["pane_layout.selected_slot_id"] as? String, "slot-2")
    XCTAssertEqual(reconcileAttributes["pane_layout.slot_count"] as? Double, 2)

    let failureAttributes = try XCTUnwrap(failure["attributes"] as? [String: Any])
    XCTAssertEqual(failureAttributes["pane_layout.validation_reason"] as? String, "invalid_layout")
  }

  private static func runtime() throws -> IbudoRuntime {
    let database = try Self.migratedDatabase()
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
  }

  private static func runtimeWithSplitSurface() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface
  ) {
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
    let rootPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface)
  }

  private static func runtimeWithSurfaceWithLines() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    lines: InMemoryTraceLineSink
  ) {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    return (runtime, surface, lines)
  }

  private static func runtimeWithSplitSurfaceWithLines() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    lines: InMemoryTraceLineSink
  ) {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface, lines)
  }

  func testRuntimeStoreFocusOperationEmitsPaneLifecycleTraceSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let placeholder = runtime.workspaceTabStore.reservePlaceholderPaneIdentity()
    _ = runtime.workspaceTabStore.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    _ = runtime.workspaceTabStore.focusPaneContent("pane-2", in: "tab-1")

    let focus = try Self.parseTraceObject(from: lines.lines, named: "pane.lifecycle.focus")
    let attributes = try XCTUnwrap(focus["attributes"] as? [String: Any])
    XCTAssertEqual(focus["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-2")
    XCTAssertEqual(attributes["pane_content.id"] as? String, "pane-2")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.kind"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.previous_focused_id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane_layout.selected_slot_id"] as? String, "slot-2")
  }

  func testRuntimeStoreStaleFocusOperationEmitsPaneLifecycleFailureTraceSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.workspaceTabStore.focusPaneContent("pane-missing", in: "tab-1")

    let failure = try Self.parseTraceObject(
      from: lines.lines,
      named: "pane.lifecycle.surface_failed"
    )
    let attributes = try XCTUnwrap(failure["attributes"] as? [String: Any])
    XCTAssertEqual(failure["status"] as? String, "failed")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-missing")
    XCTAssertEqual(attributes["pane_content.id"] as? String, "pane-missing")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.previous_focused_id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane_layout.selected_slot_id"] as? String, "slot-1")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "pane_focus_missing")
    XCTAssertEqual(attributes["failure.message"] as? String, "pane_focus_missing")
    XCTAssertEqual(attributes["failure.reason"] as? String, "pane_focus_missing")
  }

  func testRuntimeStoreCloseOperationEmitsPaneLifecycleTraceSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let placeholder = runtime.workspaceTabStore.reservePlaceholderPaneIdentity()
    _ = runtime.workspaceTabStore.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )

    _ = runtime.workspaceTabStore.closePaneContent("pane-2", in: "tab-1")

    let close = try Self.parseTraceObject(from: lines.lines, named: "pane.lifecycle.close")
    let attributes = try XCTUnwrap(close["attributes"] as? [String: Any])
    XCTAssertEqual(close["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-2")
    XCTAssertEqual(attributes["pane_content.id"] as? String, "pane-2")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.kind"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.previous_focused_id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane_layout.selected_slot_id"] as? String, "slot-1")
  }

  func testRuntimeRouteContextReflectsSelectedWorkspaceTab() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    XCTAssertEqual(context.focusedWindowID, "window-1")
    XCTAssertEqual(context.workspaceTab?.id, "tab-2")
    XCTAssertEqual(context.workspaceTab?.index, 2)
  }

  func testOpenCommandPaletteActionOpensController() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-1")
  }

  func testOpenCommandPaletteActionDoesNotCloseAlreadyOpenPalette() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )

    runtime.commandPaletteController.open(
      context: ActionContextSnapshot(focusedWindowID: "window-1"))
    let result = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-2")
    )

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-2")
  }

  func testOpenCommandPaletteActionCanDispatchOffMainActor() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in }
    )
    let dispatcher = runtime.commandRoutingRuntime.dispatcher

    let result = await Task.detached {
      dispatcher.dispatch(
        ActionRequest(id: "command_palette.open"),
        context: ActionContextSnapshot(focusedWindowID: "window-1")
      )
    }.value

    for _ in 0..<5 {
      await Task.yield()
    }

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
    )
    XCTAssertTrue(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(runtime.commandPaletteController.openedContext?.focusedWindowID, "window-1")
  }

  func testPaletteDispatchUnavailableActionRecordsActivityEvent() throws {
    let database = try Self.migratedDatabase()
    let shellActions = ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      shellActions: shellActions
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.primaryAction.actionID,
      "diagnostics.copy_action_context"
    )
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
    XCTAssertEqual(events[0].draft.diagnosticCode, "missing_action_context_copy")
  }

  func testFailedWorkspaceTabDispatchActivityIncludesWorkspaceTabContext() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: Self.testTraceRecorder(),
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore,
            traceContext: traceContext
          )
        }
      )
    )

    let events = try runtime.activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { draft in
        draft.draft.eventType == "command.dispatch.unavailable"
          && draft.draft.diagnosticCode == "last_workspace_tab"
      })?.draft
    else {
      return XCTFail("Expected unavailable workspace tab close event to be recorded")
    }

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        )
      )
    )
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.scopeType, .tab)
    XCTAssertEqual(event.context.scopeID, "tab-1")
    XCTAssertNotNil(event.traceID)
    XCTAssertNotNil(event.spanID)
  }

  func testPaletteSearchDoesNotBlockOnUsageScoreLoad() throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        Thread.sleep(forTimeInterval: 0.4)
        return [:]
      }
    )

    let start = Date()

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy")

    XCTAssertLessThan(Date().timeIntervalSince(start), 0.2)
  }

  func testPaletteRefreshesWhenPersistedUsageScoresLoad() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        Thread.sleep(forTimeInterval: 0.05)
        return ["diagnostics.copy_action_context": 80]
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())

    XCTAssertNotEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")

    for _ in 0..<20 where runtime.commandPaletteController.results.sections.first?.title != "Recent"
    {
      try await Task.sleep(nanoseconds: 20_000_000)
    }

    XCTAssertEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      runtime.commandPaletteController.results.sections.first?.rows.first?.actionID,
      "diagnostics.copy_action_context"
    )
  }

  func testInitialUsageScoreLoadCannotOverwriteRecordedUse() async throws {
    let database = try Self.migratedDatabase()
    let runtimeTraceRecorder = Self.testTraceRecorder()
    let firstLoadCanFinish = DispatchSemaphore(value: 0)
    let loadCounter = UsageScoreLoadCounter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      usageScores: {
        if loadCounter.next() == 1 {
          _ = firstLoadCanFinish.wait(timeout: .now() + 2)
          return [:]
        }

        return ["diagnostics.copy_action_context": 80]
      }
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy")
    runtime.commandPaletteController.runSelected()

    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(loadCounter.current, 1)
    firstLoadCanFinish.signal()
    try await Task.sleep(nanoseconds: 50_000_000)

    runtime.commandPaletteController.open(context: ActionContextSnapshot())

    XCTAssertEqual(runtime.commandPaletteController.results.sections.first?.title, "Recent")
    XCTAssertEqual(
      runtime.commandPaletteController.results.sections.first?.rows.first?.actionID,
      "diagnostics.copy_action_context"
    )
  }

  func testDuplicateShortcutActionBindingsDoNotCrashRuntimeBootstrap() throws {
    let database = try Self.migratedDatabase()
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-p"),
          value: .action("command_palette.open", payload: [:])
        ),
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-shift-p"),
          value: .action("command_palette.open", payload: [:])
        ),
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "config.toml"),
        keymapURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    XCTAssertNoThrow(
      try RuntimeLaunchBootstrap.runtime(
        configuration: configuration,
        database: database,
        runtimeTraceRecorder: Self.testTraceRecorder(),
        copyToPasteboard: { _ in }
      ))
  }

  func testRootSearchContextIncludesFocusedPaneAndPanelContexts() {
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
        focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal"),
        activePanelMode: .git
      ))

    XCTAssertEqual(contexts, [.terminalPane, .gitPanel, .workspaceTab, .workspace])
  }

  func testRootSearchContextIncludesTerminalLikeContextsForSSHTerminalPane() {
    let contexts = ActionContextDeriver.activeContexts(
      for: ActionContextSnapshot(
        workspaceTab: WorkspaceTabContext(id: "workspace-tab-0", index: 0, title: "Workspace"),
        focusedPane: PaneActionContext(id: "pane-1", index: 0, kind: .sshTerminal, title: "SSH"),
        activePanelMode: .git
      ))

    XCTAssertEqual(contexts, [.sshPane, .terminalPane, .gitPanel, .workspaceTab, .workspace])
  }

  func testRuntimeRecordsShortcutDiagnosticsAtLaunch() throws {
    let database = try Self.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let configuration = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-y"),
          value: .action("missing.action", payload: [:])
        )
      ]),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "config.toml"),
        keymapURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
          "keymap.jsonc")
      ),
      createdFiles: [],
      configState: .defaulted,
      keymapState: .loaded,
      diagnostics: []
    )

    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      recorder: recorder
    )

    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.shortcut.invalid action_id=missing.action "
            + "context=Workspace shortcut=cmd-y diagnostic_code=unknown_action_id"
        )
      ]
    )
  }

  func testRuntimeStartupCommandRoutingSpanIsChildOfRuntimeSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )

    let runtimeRecord = try Self.parseTraceObject(
      from: lines.lines,
      named: "startup.runtime"
    )
    let commandRoutingRecord = try Self.parseTraceObject(
      from: lines.lines,
      named: "startup.command_routing"
    )

    let runtimeTraceID = try XCTUnwrap(runtimeRecord["traceId"] as? String)
    let runtimeSpanID = try XCTUnwrap(runtimeRecord["spanId"] as? String)
    let commandRoutingTraceID = try XCTUnwrap(commandRoutingRecord["traceId"] as? String)
    let commandRoutingParentSpanID = try XCTUnwrap(commandRoutingRecord["parentSpanId"] as? String)

    XCTAssertEqual(runtimeTraceID, commandRoutingTraceID)
    XCTAssertEqual(runtimeSpanID, commandRoutingParentSpanID)
  }

  func testPaletteDispatchUnavailableActionCarriesTraceContextToActivityEvent() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let activityEventStore = ActivityEventStore(database: database)
    let shellActions = ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      shellActions: shellActions
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })?
        .draft
    else {
      return XCTFail("Expected unavailable command dispatch activity event to be recorded")
    }

    XCTAssertEqual(event.actionID, "diagnostics.copy_action_context")
    let eventTraceID = try XCTUnwrap(event.traceID)
    let eventSpanID = try XCTUnwrap(event.spanID)

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let traceID = try XCTUnwrap(dispatchRecord["traceId"] as? String)
    let spanID = try XCTUnwrap(dispatchRecord["spanId"] as? String)

    XCTAssertEqual(eventTraceID, traceID)
    XCTAssertEqual(eventSpanID, spanID)

    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["action.id"] as? String, "diagnostics.copy_action_context")
    XCTAssertEqual(attributes["action.source"] as? String, "command_palette")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_action_context_copy")
  }

  private static func migratedDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }

  private static func testTraceRecorder(
    lineSink: @escaping @Sendable (String) -> Void = { _ in }
  ) -> RuntimeTraceRecorder {
    RuntimeTraceRecorder(lineSink: lineSink)
  }

  private static func twoPaneSnapshot(secondPaneID: PaneContentID) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: ["pane-1"],
          selectedContentID: "pane-1",
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: [secondPaneID],
          selectedContentID: secondPaneID,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )
  }

  private static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeTraceParseError.missingTraceLine(name: name)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }
}

private enum RuntimeTraceParseError: Error {
  case missingTraceLine(name: String)
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}

private final class UsageScoreLoadCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  func next() -> Int {
    lock.lock()
    defer { lock.unlock() }
    value += 1
    return value
  }

  var current: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
