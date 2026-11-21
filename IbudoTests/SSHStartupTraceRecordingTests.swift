import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

#if !IBUDO_COMPONENT_TESTS
@testable import Ibudo
#endif
@testable import IbudoAppShell

@MainActor
final class SSHStartupTraceRecordingTests: XCTestCase {
  func testStartupWarningPersistsOnlyAllowedDataAndTraceCorrelation() throws {
    let sink = RuntimeTraceLineSink()
    let secret = "PRIVATE_STARTUP_SENTINEL"
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).appendingPathExtension("sqlite")
    defer { try? FileManager.default.removeItem(at: databaseURL) }
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [
      .initialSchema, .commandUsageSchema, .activityEventsSchema,
    ]).migrate(database)
    let store = ActivityEventStore(database: database)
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
    let first = try XCTUnwrap(store.recent(limit: 10).first?.draft)
    XCTAssertEqual(first.category, .ssh)
    XCTAssertEqual(first.eventType, "ssh.startup.warning")
    XCTAssertEqual(first.severity, .warning)
    XCTAssertEqual(first.status, .failed)
    XCTAssertEqual(first.summary, "SSH directory tracking did not activate")
    XCTAssertEqual(first.diagnosticCode, "activation_timeout")
    XCTAssertEqual(first.recovery, .retryable)
    XCTAssertEqual(first.durationMS, 31_000)
    XCTAssertEqual(
      first.metadata.filter { $0.key != "producer_instance" },
      [
        "ssh_startup_phase": .string("directory_tracking_inactive"),
        "ssh_startup_reason": .string("activation_timeout"),
        "producer_kind": .string("client"),
      ])
    XCTAssertNotNil(first.metadata["producer_instance"])
    XCTAssertEqual(first.context.workspaceTabID?.rawValue, "workspace")
    XCTAssertEqual(first.context.paneID?.rawValue, "pane")
    XCTAssertEqual(first.context.paneKind, .sshTerminal)
    XCTAssertEqual(first.context.scopeType, .pane)
    XCTAssertEqual(first.context.scopeID, "pane")
    XCTAssertEqual(first.traceID, record["traceId"] as? String)
    XCTAssertEqual(first.spanID, record["spanId"] as? String)
    XCTAssertNotNil(first.traceID)
    XCTAssertNotNil(first.spanID)
    XCTAssertFalse(String(describing: first).contains(secret))

    try database.close()
    let reopened = try AppDatabase.open(at: databaseURL)
    defer { try? reopened.close() }
    let persisted = try XCTUnwrap(ActivityEventStore(database: reopened).recent(limit: 10).first?.draft)
    XCTAssertEqual(persisted, first)
  }

  func testStartupWarningsOnlyForFinalActionableOutcomes() throws {
    let store = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    for (phase, reason) in [
      ("directory_tracking_inactive", "activation_timeout"),
      ("stopped", "remote_services_unavailable"),
      ("stopped", "remote_services_degraded"),
    ] {
      TerminalRuntimeBootstrap.recordTraceEvent(
        TerminalRuntimeTraceEvent(
          name: "terminal.ssh.startup_transition", paneContentID: "pane", state: .running,
          metadataAttributes: [
            "ssh_startup_phase": phase, "ssh_startup_reason": reason,
            "ssh_startup_elapsed_ms": "42",
          ]),
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), activityEventStore: store)
    }
    let records = try store.recent(limit: 10).map(\.draft)
    XCTAssertEqual(records.count, 3)
    XCTAssertEqual(Set(records.compactMap(\.diagnosticCode)), Set([
      "activation_timeout", "remote_services_unavailable", "remote_services_degraded",
    ]))
    XCTAssertTrue(records.allSatisfy { $0.severity == .warning && $0.status == .failed })

    for (phase, reason) in [
      ("connecting", "started"), ("ready", "directory_tracking_accepted"),
      ("stopped", "connection_cancelled"), ("stopped", "connection_ended"),
      ("stopped", "connection_failed"), ("ready", "activation_timeout"),
      ("directory_tracking_inactive", "remote_services_degraded"),
      ("PRIVATE_PHASE", "activation_timeout"),
      ("stopped", "PRIVATE_REASON"),
    ] {
      TerminalRuntimeBootstrap.recordTraceEvent(
        TerminalRuntimeTraceEvent(
          name: "terminal.ssh.startup_transition", paneContentID: "pane", state: .running,
          metadataAttributes: [
            "ssh_startup_phase": phase, "ssh_startup_reason": reason,
            "ssh_startup_elapsed_ms": "42",
          ]),
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), activityEventStore: store)
    }
    for malformedDuration in [nil, "-1", "300001", "nan"] as [String?] {
      var attributes = [
        "ssh_startup_phase": "stopped",
        "ssh_startup_reason": "remote_services_unavailable",
      ]
      attributes["ssh_startup_elapsed_ms"] = malformedDuration
      TerminalRuntimeBootstrap.recordTraceEvent(
        TerminalRuntimeTraceEvent(
          name: "terminal.ssh.startup_transition", paneContentID: "pane", state: .running,
          metadataAttributes: attributes),
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), activityEventStore: store)
    }
    let persisted = try store.recent(limit: 10).map(\.draft)
    XCTAssertEqual(persisted.count, 7)
    XCTAssertEqual(persisted.filter { $0.durationMS == nil }.count, 4)
    XCTAssertTrue(persisted.filter { $0.durationMS == nil }.allSatisfy {
      $0.diagnosticCode == "remote_services_unavailable"
        && $0.metadata["ssh_startup_phase"] == .string("stopped")
    })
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

  func testReconnectReplacesSSHPaneInPlaceAndKeepsItWhenProfileIsMissing() async throws {
    let profile = try SSHProfilesRuntimeIntegrationTests.profile()
    let reader = SSHProfilesMutableProfileReader(.valid(profile))
    let sink = RuntimeTraceLineSink()
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      profileRuntime: SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] }),
      profileRead: reader.read,
      adapter: RecordingRuntimeMetadataTerminalAdapter(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let surface = try XCTUnwrap(
      WorkspaceTabActionContextProjection(
        workspaceTabStore: runtime.workspaceTabStore,
        bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
      ).selectedBonsplitSurface())
    try await SSHProfilesRuntimeIntegrationTests.connect(profile, in: runtime)
    let original = try XCTUnwrap(sshPaneIDs(runtime).first)
    let reconnect = runtime.terminalRuntimeBootstrap.reconnectSSHPane

    let connected = await reconnect(original)
    XCTAssertTrue(connected)
    let replacement = try XCTUnwrap(sshPaneIDs(runtime).first)
    XCTAssertEqual(sshPaneIDs(runtime), [replacement])
    XCTAssertNotEqual(replacement, original)
    XCTAssertEqual(surface.focusInSlotTarget(index: 2, from: replacement), .succeeded(replacement))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, replacement)

    reader.result = nil
    let missing = await reconnect(replacement)
    XCTAssertFalse(missing)
    XCTAssertEqual(sshPaneIDs(runtime), [replacement])
    let records = try sink.records(named: "action.dispatch").filter {
      let attributes = $0["attributes"] as? [String: Any]
      return attributes?["action.source"] as? String == "ssh_reconnect"
        && attributes?["action.id"] as? String == "ssh.connect_profile"
    }
    XCTAssertEqual(records.count, 2)
    XCTAssertEqual(records.first?["status"] as? String, "succeeded")
    XCTAssertEqual(records.last?["status"] as? String, "failed")
    XCTAssertFalse(String(describing: records).contains(profile.address))
  }

  private func sshPaneIDs(_ runtime: IbudoRuntime) -> [PaneContentID] {
    runtime.workspaceTabStore.tabs.flatMap(\.paneContents).filter { $0.kind == .sshTerminal }
      .map(\.id)
  }
}
