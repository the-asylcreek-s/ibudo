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
        id: "workspace_tab.clear_title",
        payload: ["workspace_tab_id": .string("tab-9")]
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
          && draft.draft.diagnosticCode == "workspace_tab_not_found"
      })?.draft
    else {
      return XCTFail("Expected unavailable workspace tab event to be recorded")
    }

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab was not found.",
          diagnosticCode: "workspace_tab_not_found"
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
