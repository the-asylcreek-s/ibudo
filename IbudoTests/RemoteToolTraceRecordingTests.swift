import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class RemoteToolTraceRecordingTests: XCTestCase {
  func testBridgeTracePreservesOnlyBoundedTypedFacts() throws {
    let sink = RuntimeTraceLineSink()
    let secret = "REMOTE_BRIDGE_PRIVATE_SENTINEL"
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.remote_tool_operation",
      workspaceTabID: WorkspaceTabID(secret), paneContentID: PaneContentID(secret),
      requestedCWD: secret, reportedCWD: secret, effectiveCWD: secret,
      state: .running, configFingerprint: secret, configLayerNames: [secret],
      metadataAttributes: [
        "remote_tool_operation": "nvim_open", "remote_tool_result": "rejected",
        "remote_tool_kind": "nvim", "remote_tool_count": "2", "remote_tool_duration_ms": "42",
        "diagnostic.code": "stale_registration", "capability": secret, "payload": secret,
        "socket": secret,
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue), activityEventStore: nil)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertEqual(record["category"] as? String, "remote_tool")
    XCTAssertEqual(record["status"] as? String, "failed")
    let attributes = try XCTUnwrap(record["attributes"] as? [String: String])
    XCTAssertEqual(
      attributes,
      [
        "remote_tool_operation": "nvim_open", "remote_tool_result": "rejected",
        "remote_tool_kind": "nvim", "remote_tool_count": "2", "remote_tool_duration_ms": "42",
        "diagnostic.code": "stale_registration",
      ])
    XCTAssertFalse(String(describing: record).contains(secret))
  }

  func testBridgeTraceDropsInvalidEnumsAndOutOfBoundsValues() throws {
    let sink = RuntimeTraceLineSink()
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.remote_tool_operation",
      paneContentID: "private-pane", state: .running,
      metadataAttributes: [
        "remote_tool_operation": "arbitrary_command", "remote_tool_result": "payload",
        "remote_tool_kind": "private-tool", "remote_tool_count": "33",
        "remote_tool_duration_ms": "300001", "diagnostic.code": "private-error",
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue), activityEventStore: nil)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertEqual(record["attributes"] as? [String: String], [:])
    XCTAssertFalse(String(describing: record).contains("private-pane"))
  }
}
