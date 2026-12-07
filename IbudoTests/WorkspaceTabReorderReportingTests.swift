import AppKit
import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

@MainActor
final class WorkspaceTabReorderReportingTests: XCTestCase {
  private typealias InMemoryTraceLineSink = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink

  func testRuntimeActionRecordsActualPositionsMovedTabAndLinkedTrace() async throws {
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"))
    let store = runtime.workspaceTabStore
    _ = store.createTab()
    _ = store.createTab()
    _ = store.renameTab("tab-1", title: "PRIVATE-TITLE")
    let context = runtime.currentActionContext()
    // The server would apply each move and send the row back; the sender stands in for that.
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        workspaceTabActions: .storeBacked(
          store,
          reorderReporter: WorkspaceTabReorderReporter(
            traceRecorder: runtime.runtimeTraceRecorder, activityStore: runtime.activityEventStore),
          titleOrderSender: { TitleOrderCommand.applying(to: store) })))
    let orders: [[WorkspaceTabID]] = [["tab-2", "tab-3", "tab-1"], ["tab-1", "tab-2", "tab-3"], ["tab-1", "tab-2", "tab-3"]]
    let cases: [(String, String?, Int, Int, String)] = [
      ("tab-1", nil, 1, 3, "succeeded"),
      ("tab-1", "tab-2", 3, 1, "succeeded"),
      ("tab-1", "tab-2", 1, 1, "unchanged"),
    ]
    for (index, (id, before, old, new, outcome)) in cases.enumerated() {
      var payload: [String: ActionPayload] = ["workspace_tab_id": .string(id)]
      if let before { payload["before_workspace_tab_id"] = .string(before) }
      let request = ActionRequest(id: "workspace_tab.reorder", payload: payload)
      let result = dispatcher.dispatch(request, context: context)
      XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
      try await eventually { store.tabs.map(\.id) == orders[index] }
      // The generic user-dispatch reporter must not duplicate the operation's success event.
      _ = ActivityLaunchRecorder.record(
        result, request: request, context: context, store: runtime.activityEventStore)
      let event = try XCTUnwrap(runtime.activityEventStore.recent(limit: 1).first?.draft)
      XCTAssertEqual(event.eventType, "workspace_tab.reorder.\(outcome)")
      XCTAssertEqual(event.context.workspaceTabID, WorkspaceTabID(id))
      XCTAssertEqual(event.context.workspaceID, context.workspace?.id)
      XCTAssertNil(event.context.paneID)
      XCTAssertEqual(event.metadata["reorder.old_position"], .number(Double(old)))
      XCTAssertEqual(event.metadata["reorder.new_position"], .number(Double(new)))
      XCTAssertEqual(
        event.metadata["reorder.before_tab_id"], before.map(ActivityMetadataValue.string) ?? .null)
      XCTAssertEqual(
        event.metadata["reorder.destination"], .string(before == nil ? "end" : "before_tab"))
      let trace = try XCTUnwrap(try traces(lines).last { $0["spanId"] as? String == event.spanID })
      XCTAssertEqual(trace["traceId"] as? String, event.traceID)
      XCTAssertEqual(trace["status"] as? String, "succeeded")
      let attributes = try XCTUnwrap(trace["attributes"] as? [String: Any])
      XCTAssertEqual(attributes["workspace_tab.id"] as? String, id)
      XCTAssertEqual(attributes["reorder.new_position"] as? Int, new)
    }
    let events = try runtime.activityEventStore.recent(limit: 100).filter {
      $0.draft.actionID == "workspace_tab.reorder"
    }
    XCTAssertEqual(events.count, 3)
    XCTAssertEqual(store.selectedTabID, "tab-3")
    XCTAssertFalse(
      lines.lines.filter { $0.contains("workspace_tab.reorder") }.joined().contains("PRIVATE-TITLE")
    )
  }

  func testReorderAvailabilityRequiresDestinationInAddressedWorkspace() throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime()
    let store = runtime.workspaceTabStore
    let source = store.selectedTabID
    guard case .created(let sameWorkspaceTab) = store.createTab() else {
      return XCTFail("Expected a destination tab")
    }
    let context = runtime.currentActionContext()
    _ = runtime.workspaceStore.createWorkspace(name: "Other")
    let foreignTab = runtime.selectedWorkspaceTabStore.selectedTabID

    func availability(before: WorkspaceTabID?) -> ActionAvailability {
      var payload: [String: ActionPayload] = ["workspace_tab_id": .string(source.rawValue)]
      if let before { payload["before_workspace_tab_id"] = .string(before.rawValue) }
      return runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace_tab.reorder", payload: payload), context: context)
    }

    let notFound = ActionAvailability.unavailable(
      ActionUnavailable(
        reason: "Destination tab is not in the addressed workspace.",
        diagnosticCode: "workspace_tab_not_found"
      ))
    XCTAssertEqual(availability(before: nil), .available)
    XCTAssertEqual(availability(before: sameWorkspaceTab), .available)
    XCTAssertEqual(availability(before: foreignTab), notFound)
    _ = store.closeTab(sameWorkspaceTab)
    XCTAssertEqual(availability(before: sameWorkspaceTab), notFound)
  }

  func testCancellationRetainsAttemptedDestinationAndRecordsOnlyOnce() throws {
    let lines = InMemoryTraceLineSink()
    let activity = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let reporter = WorkspaceTabReorderReporter(
      traceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue), activityStore: activity)
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    _ = store.createTab()
    let strip = WorkspaceTabDragScrollView()
    strip.update(
      model: store.workspaceTabStripModel(), dispatch: success,
      onDragCancelled: {
        reporter.recordCancellation($0, workspaceID: "origin-workspace")
      })
    strip.captureDrag(tabID: "tab-1")
    strip.updateInsertionIndex(3)
    strip.draggingExited(nil)
    strip.cancelDrag()
    strip.cancelDrag()
    let events = try activity.recent(limit: 10)
    XCTAssertEqual(events.count, 1)
    let event = try XCTUnwrap(events.first?.draft)
    XCTAssertEqual(event.eventType, "workspace_tab.reorder.cancelled")
    XCTAssertEqual(event.context.workspaceID, "origin-workspace")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.attentionState, .none)
    XCTAssertEqual(event.severity, .info)
    XCTAssertEqual(event.metadata["reorder.old_position"], .number(1))
    XCTAssertEqual(event.metadata["reorder.new_position"], .number(1))
    XCTAssertEqual(event.metadata["reorder.proposed_position"], .number(3))
    XCTAssertEqual(event.metadata["reorder.destination"], .string("end"))
    XCTAssertEqual(event.metadata["reorder.cancellation_reason"], .string("not_dropped"))
    let trace = try XCTUnwrap(try traces(lines).first { $0["spanId"] as? String == event.spanID })
    XCTAssertEqual(trace["status"] as? String, "cancelled")
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1", "tab-2", "tab-3"])
  }

  func testModelChangeAndViewRemovalUseCapturedReporterWithoutInventingDestination() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let strip = WorkspaceTabDragScrollView()
    var original: [WorkspaceTabDragCancellation] = []
    var replacement: [WorkspaceTabDragCancellation] = []
    strip.update(
      model: store.workspaceTabStripModel(), dispatch: success,
      onDragCancelled: { original.append($0) })
    strip.captureDrag(tabID: "tab-2")
    _ = store.createTab()
    strip.update(
      model: store.workspaceTabStripModel(), dispatch: success,
      onDragCancelled: { replacement.append($0) })
    strip.cancelDrag()
    XCTAssertEqual(original.count, 1)
    XCTAssertTrue(replacement.isEmpty)
    XCTAssertEqual(original.first?.reason, .modelChanged)
    XCTAssertEqual(original.first?.oldPosition, 2)
    XCTAssertEqual(original.first?.hadDestination, false)
    XCTAssertNil(original.first?.proposedPosition)
    strip.captureDrag(tabID: "tab-3")
    strip.cancelDrag(reason: .viewRemoved)
    strip.cancelDrag()
    XCTAssertEqual(replacement.count, 1)
    XCTAssertEqual(replacement.first?.reason, .viewRemoved)
  }

  func testAcceptedDropClearsCancellationBeforeSynchronousModelRefreshAndCompletion() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    _ = store.createTab()
    let strip = WorkspaceTabDragScrollView()
    var cancellations: [WorkspaceTabDragCancellation] = []
    var requests: [ActionRequest] = []
    strip.update(
      model: store.workspaceTabStripModel(),
      dispatch: { request in
        requests.append(request)
        _ = store.reorderTab("tab-2", before: "tab-1")
        strip.update(
          model: store.workspaceTabStripModel(), dispatch: self.success,
          onDragCancelled: { cancellations.append($0) })
        return self.success(request)
      }, onDragCancelled: { cancellations.append($0) })
    strip.captureDrag(tabID: "tab-2")
    XCTAssertTrue(strip.commitDrop(before: "tab-1"))
    strip.cancelDrag()  // Native drag completion runs after dispatch and projection refresh.
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(store.tabs.map(\.id), ["tab-2", "tab-1"])
    XCTAssertTrue(cancellations.isEmpty)
  }

  private func success(_ request: ActionRequest) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: request.id))
  }

  private func traces(_ sink: InMemoryTraceLineSink) throws -> [[String: Any]] {
    try sink.lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }
}
