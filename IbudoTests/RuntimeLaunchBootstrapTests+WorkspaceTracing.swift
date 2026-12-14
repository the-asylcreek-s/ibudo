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
  func testFailedWorkspaceTabDispatchActivityIncludesWorkspaceTabContext() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: InMemoryActivityEventSink(),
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
