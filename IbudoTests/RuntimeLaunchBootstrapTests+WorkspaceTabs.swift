import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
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

  func testWorkspaceTabGotoSelectsExactExistingIndex() throws {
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

    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let availability = runtime.actionDispatcher.availability(request, context: context)
    let result = runtime.actionDispatcher.dispatch(request, context: context)

    XCTAssertEqual(availability, .available)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }

  func testWorkspaceTabGotoZeroSelectsLastTab() throws {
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
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")
  }

  func testWorkspaceTabGotoRejectsMissingPositiveIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
    let expected = ActionUnavailable(
      reason: "Workspace tab index is not available.",
      diagnosticCode: "workspace_tab_index_not_found"
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let availability = runtime.actionDispatcher.availability(request, context: context)
    let result = runtime.actionDispatcher.dispatch(request, context: context)

    XCTAssertEqual(availability, .unavailable(expected))
    XCTAssertEqual(result, .unavailable(expected))
  }

  func testWorkspaceTabGotoRejectsIndexAboveNine() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(10)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    )
  }

  func testWorkspaceTabGotoRejectsNonFiniteIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(.infinity)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    )
  }

  func testWorkspaceTabGotoEmitsNavigationSpanWithRequestedIndex() throws {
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

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.operation.navigate"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "workspace_tab.goto")
    XCTAssertEqual(attributes["workspace_tab.navigation"] as? String, "goto")
    XCTAssertEqual(attributes["workspace_tab.index"] as? Double, 0)
    XCTAssertEqual(attributes["workspace_tab.resolved_id"] as? String, "tab-2")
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
}
