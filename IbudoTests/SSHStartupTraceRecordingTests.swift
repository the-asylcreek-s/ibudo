import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import Ibudo
@testable import IbudoAppShell

@MainActor
final class SSHStartupTraceRecordingTests: XCTestCase {
  func testStartupTraceFiltersPrivateDataAndCreatesNoActivity() throws {
    let sink = RuntimeTraceLineSink()
    let secret = "PRIVATE_STARTUP_SENTINEL"
    let store = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.startup_transition", workspaceTabID: "workspace", paneContentID: "pane",
      requestedCWD: secret, reportedCWD: secret, effectiveCWD: secret, state: .running,
      configFingerprint: secret, configLayerNames: [secret],
      metadataAttributes: [
        "ssh_startup_phase": "directory_tracking_inactive",
        "ssh_startup_reason": "activation_timeout", "ssh_startup_elapsed_ms": "31000",
        "host": secret, "profile": secret, "credential": secret, "argv": secret,
        "environment": secret, "path": secret, "raw_output": secret, "generation": secret,
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event, runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue),
      activityEventStore: store)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(
      record["attributes"] as? [String: String],
      [
        "pane_content_id": "pane", "workspace_tab_id": "workspace",
        "ssh_startup_phase": "directory_tracking_inactive",
        "ssh_startup_reason": "activation_timeout", "ssh_startup_elapsed_ms": "31000",
      ])
    XCTAssertFalse(String(describing: record).contains(secret))
    XCTAssertTrue(try store.recent(limit: 10).isEmpty)
  }

  func testStartupTraceRejectsUnknownValuesAndInvalidDurations() throws {
    for duration in ["-1", "300001", "nan", "9999999999999999999999999999"] {
      let sink = RuntimeTraceLineSink()
      let event = TerminalRuntimeTraceEvent(
        name: "terminal.ssh.startup_transition", paneContentID: "pane", state: .running,
        metadataAttributes: [
          "ssh_startup_phase": "PRIVATE_PHASE", "ssh_startup_reason": "PRIVATE_REASON",
          "ssh_startup_elapsed_ms": duration,
        ])
      TerminalRuntimeBootstrap.recordTraceEvent(
        event, runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue),
        activityEventStore: nil)
      let record = try XCTUnwrap(sink.record(named: event.name))
      XCTAssertEqual(record["attributes"] as? [String: String], ["pane_content_id": "pane"])
    }
  }

  func testCancellationTraceStatus() throws {
    for (name, attributes) in [
      ("terminal.ssh.startup_transition", ["ssh_startup_reason": "connection_cancelled"]),
      ("terminal.ssh.remote_capability_operation", ["ssh_capability_result": "cancelled"]),
    ] {
      let sink = RuntimeTraceLineSink()
      TerminalRuntimeBootstrap.recordTraceEvent(
        TerminalRuntimeTraceEvent(
          name: name, paneContentID: "pane", state: .running, metadataAttributes: attributes),
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue), activityEventStore: nil)
      XCTAssertEqual(try sink.record(named: name)?["status"] as? String, "cancelled")
    }
  }

  func testReconnectUsesProductionTraceRecorderForSuccessAndFailure() async throws {
    let profile = try SSHProfilesRuntimeIntegrationTests.profile()
    let reader = SSHProfilesMutableProfileReader(.valid(profile))
    let sink = RuntimeTraceLineSink()
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      profileRuntime: SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] }),
      profileRead: reader.read,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let reconnect = try XCTUnwrap(runtime.terminalRuntimeBootstrap.reconnectSSHProfile)
    let connected = await reconnect(profile.id)
    XCTAssertTrue(connected)
    reader.result = nil
    let missing = await reconnect(profile.id)
    XCTAssertFalse(missing)
    let records = try sink.records(named: "action.dispatch").filter {
      ($0["attributes"] as? [String: Any])?["action.source"] as? String == "ssh_startup_progress"
    }
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(records.first?["status"] as? String, "succeeded")
    XCTAssertEqual(records.last?["status"] as? String, "failed")
    XCTAssertFalse(String(describing: records).contains(profile.address))
  }
}
