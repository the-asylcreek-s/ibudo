import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

extension RuntimeLaunchBootstrapTests {
  func testPaneSplitRightDispatchEmitsOperationSpan() throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()
    _ = runtime.paneCreateServer
    let context = runtime.currentActionContext(focusedWindowID: "window-1")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.split_right",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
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

  /// Keyboard, palette and local control take the async path.
  func testPaneSplitRightAsyncDispatchEmitsOperationSpan() async throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()
    _ = runtime.paneCreateServer

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "pane.split_right",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1"))

    guard case .succeeded = result else { return XCTFail("Expected success, got \(result)") }
    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.split_right")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane.direction"] as? String, "right")
  }

  func testPaneMoveRightAsyncDispatchEmitsOperationSpan() async throws {
    let (runtime, _, lines) = try Self.runtimeWithSplitSurfaceWithLines()
    let commands = ServerSessionCommands()
    let channel = HeldCommandChannel.attach(to: commands)
    runtime.sessionCommandsForTesting = commands

    let result = try await runtime.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "pane.move_right",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1"))

    guard case .succeeded = result else { return XCTFail("Expected success, got \(result)") }
    XCTAssertEqual(channel.sent.map(\.operation), ["pane.move_to_slot"])
    let record = try Self.parseTraceObject(from: lines.lines, named: "pane.operation.move")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "pane.move_right")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane.id"] as? String, "pane-1")
    XCTAssertEqual(attributes["pane.direction"] as? String, "right")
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

  func testRuntimeWorkspaceLifecycleOperationsEmitTraceSpans() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    XCTAssertEqual(runtime.createWorkspace(name: "Feature"), .created("workspace-1"))
    XCTAssertEqual(runtime.selectWorkspace(WorkspaceStore.defaultWorkspaceID), .selected("base"))
    XCTAssertEqual(runtime.selectWorkspace("workspace-1"), .selected("workspace-1"))
    XCTAssertEqual(
      runtime.workspaceStore.renameWorkspace("workspace-1", name: "Renamed"),
      .renamed("workspace-1"))
    XCTAssertEqual(
      runtime.deleteWorkspace(WorkspaceStore.defaultWorkspaceID),
      .protectedDefault("base")
    )
    XCTAssertEqual(
      runtime.deleteWorkspace("workspace-1"),
      .deleted("workspace-1", selectedWorkspaceID: "base")
    )

    let create = try Self.parseTraceObject(from: lines.lines, named: "workspace.lifecycle.create")
    let createAttributes = try XCTUnwrap(create["attributes"] as? [String: Any])
    XCTAssertEqual(create["status"] as? String, "succeeded")
    XCTAssertEqual(createAttributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(createAttributes["workspace.name"] as? String, "Feature")
    XCTAssertEqual(createAttributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(createAttributes["workspace.selected_tab_id"] as? String, "tab-2")

    let select = try Self.parseTraceObject(from: lines.lines, named: "workspace.lifecycle.select")
    let selectAttributes = try XCTUnwrap(select["attributes"] as? [String: Any])
    XCTAssertEqual(selectAttributes["workspace.id"] as? String, "base")
    XCTAssertEqual(selectAttributes["workspace.name"] as? String, "base")
    XCTAssertEqual(selectAttributes["workspace.index"] as? Double, 1)
    XCTAssertEqual(selectAttributes["workspace.selected_tab_id"] as? String, "tab-1")

    let rename = try Self.parseTraceObject(from: lines.lines, named: "workspace.lifecycle.rename")
    let renameAttributes = try XCTUnwrap(rename["attributes"] as? [String: Any])
    XCTAssertEqual(renameAttributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(renameAttributes["workspace.name"] as? String, "Renamed")
    XCTAssertEqual(renameAttributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(renameAttributes["workspace.selected_tab_id"] as? String, "tab-2")

    let deleteRequest = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace.lifecycle.delete_requested"
    )
    let deleteRequestAttributes = try XCTUnwrap(deleteRequest["attributes"] as? [String: Any])
    XCTAssertEqual(deleteRequestAttributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(deleteRequestAttributes["workspace.name"] as? String, "Renamed")
    XCTAssertEqual(deleteRequestAttributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(deleteRequestAttributes["workspace.selected_tab_id"] as? String, "tab-2")

    let deleteBlocked = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace.lifecycle.delete_blocked"
    )
    let deleteBlockedAttributes = try XCTUnwrap(deleteBlocked["attributes"] as? [String: Any])
    XCTAssertEqual(deleteBlocked["status"] as? String, "failed")
    XCTAssertEqual(deleteBlockedAttributes["workspace.id"] as? String, "base")
    XCTAssertEqual(deleteBlockedAttributes["workspace.name"] as? String, "base")
    XCTAssertEqual(deleteBlockedAttributes["diagnostic.code"] as? String, "protected_default")

    let delete = try Self.parseTraceObject(from: lines.lines, named: "workspace.lifecycle.delete")
    let deleteAttributes = try XCTUnwrap(delete["attributes"] as? [String: Any])
    XCTAssertEqual(delete["status"] as? String, "succeeded")
    XCTAssertEqual(deleteAttributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(deleteAttributes["workspace.name"] as? String, "Renamed")
    XCTAssertEqual(deleteAttributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(deleteAttributes["workspace.selected_tab_id"] as? String, "tab-2")
  }
}
