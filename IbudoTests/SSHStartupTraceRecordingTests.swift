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
  func testStartupTraceRecordsOnlyAllowedAttributesAndNoActivityEvent() throws {
    let sink = RuntimeTraceLineSink()
    let secret = "PRIVATE_STARTUP_SENTINEL"
    let store = InMemoryActivityEventSink()
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.startup_transition", workspaceTabID: "workspace", paneContentID: "pane",
      requestedCWD: secret, reportedCWD: secret, effectiveCWD: secret, state: .running,
      configFingerprint: secret, configLayerNames: [secret],
      metadataAttributes: [
        "ssh_startup_phase": "connecting", "ssh_startup_reason": "started",
        "host": secret, "profile": secret, "credential": secret, "argv": secret,
        "environment": secret, "path": secret, "raw_output": secret, "generation": secret,
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event, runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue),
      activityEventStore: store)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertFalse(String(describing: record).contains(secret))
    XCTAssertEqual(
      record["attributes"] as? [String: String],
      [
        "pane_content_id": "pane", "workspace_tab_id": "workspace",
        "ssh_startup_phase": "connecting", "ssh_startup_reason": "started",
      ])
    XCTAssertTrue(try store.recent(limit: 10).isEmpty)
  }

  func testStartupTraceRejectsUnknownValues() throws {
    let sink = RuntimeTraceLineSink()
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.ssh.startup_transition", paneContentID: "pane", state: .running,
      metadataAttributes: [
        "ssh_startup_phase": "PRIVATE_PHASE", "ssh_startup_reason": "PRIVATE_REASON",
      ])
    TerminalRuntimeBootstrap.recordTraceEvent(
      event, runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue),
      activityEventStore: nil)
    let record = try XCTUnwrap(sink.record(named: event.name))
    XCTAssertEqual(record["attributes"] as? [String: String], ["pane_content_id": "pane"])
  }

  func testManagedReconnectDoesNotDispatchLegacyActionsForLocalSSH() async throws {
    let profile = try SSHProfilesRuntimeIntegrationTests.profile()
    let reader = SSHProfilesMutableProfileReader(.valid(profile))
    let sink = RuntimeTraceLineSink()
    let runtime = try SSHProfilesRuntimeIntegrationTests.runtime(
      profileRuntime: SSHProfileRuntimeStore(loadProfiles: { [.valid(profile)] }),
      profileRead: reader.read,
      adapter: RecordingRuntimeMetadataTerminalAdapter(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    try await SSHProfilesRuntimeIntegrationTests.connect(profile, in: runtime)
    let pane = try XCTUnwrap(sshPaneIDs(runtime).first)

    let accepted = await runtime.terminalRuntimeBootstrap.reconnectSSHPane(pane)
    XCTAssertFalse(accepted)
    XCTAssertEqual(sshPaneIDs(runtime), [pane])
    let records = try sink.records(named: "action.dispatch").filter {
      let attributes = $0["attributes"] as? [String: Any]
      return attributes?["action.source"] as? String == "ssh_reconnect"
    }
    XCTAssertTrue(records.isEmpty)
  }

  private func sshPaneIDs(_ runtime: IbudoRuntime) -> [PaneContentID] {
    runtime.workspaceTabStore.tabs.flatMap(\.paneContents).filter { $0.kind == .sshTerminal }
      .map(\.id)
  }
}
