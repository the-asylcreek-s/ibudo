import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHRemoteFilesTraceRecordingTests: XCTestCase {
  func testFilesTracePersistsOnlyBoundedFacts() throws {
    let sink = RuntimeTraceLineSink()
    let secret = "PRIVATE_REMOTE_FILES_SENTINEL"
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.remote_files_operation",
      workspaceTabID: WorkspaceTabID(secret), paneContentID: PaneContentID(secret),
      requestedCWD: secret, reportedCWD: secret, effectiveCWD: secret,
      state: .running, configFingerprint: secret, configLayerNames: [secret],
      metadataAttributes: [
        "files_method": "fs.read", "files_result": "read_failure",
        "files_read_error": "permission_denied", "files_duration_ms": "42",
        "files_bytes": "16", "files_count": "1", "path": secret, "root": secret,
        "profile": secret, "credential": secret, "destination": secret,
        "helper": secret, "payload": secret, "tool_instance": secret,
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event, runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue),
      activityEventStore: nil)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(
      record["attributes"] as? [String: String],
      [
        "files_method": "fs.read", "files_result": "read_failure",
        "files_read_error": "permission_denied", "files_duration_ms": "42",
        "files_bytes": "16", "files_count": "1",
      ])
    XCTAssertFalse(String(describing: record).contains(secret))
  }

  func testFilesTraceDropsUnknownAndOutOfRangeValues() throws {
    let sink = RuntimeTraceLineSink()
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.remote_files_operation", paneContentID: "private-pane",
      state: .running,
      metadataAttributes: [
        "files_method": "private-method", "files_result": "private-result",
        "files_read_error": "private-error", "files_duration_ms": "600001",
        "files_bytes": "65537", "files_count": "-1",
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event, runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue),
      activityEventStore: nil)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertEqual(record["attributes"] as? [String: String], [:])
    XCTAssertFalse(String(describing: record).contains("private-"))
  }
}
