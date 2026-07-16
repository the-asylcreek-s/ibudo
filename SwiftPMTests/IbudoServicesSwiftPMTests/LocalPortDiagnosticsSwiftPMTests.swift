import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Testing

@Suite("LocalPortDiagnosticsSwiftPMTests")
struct LocalPortDiagnosticsSwiftPMTests {
  @Test
  func refreshSpanRecordsBoundedAllowedAttributes() throws {
    let sink = InMemoryDiagnosticsTraceLineSink()
    let diagnostics = LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let request = LocalPortRefreshRequest(
      requestID: LocalPortRequestID("trace-1"),
      refreshGeneration: 9,
      reason: .contextChanged,
      context: LocalPortRequestContext(
        workspaceID: WorkspaceID("workspace-1"),
        workspaceTabID: WorkspaceTabID("tab-1"),
        paneContentID: PaneContentID("pane-1"),
        localCWD: "/Users/example/project",
        remoteContextState: LocalPortRemoteContextState(processState: .running, capabilityState: .unavailable)
      )
    )

    let span = diagnostics.startRefreshSpan(request: request)
    diagnostics.finishRefreshSpan(span, snapshot: Self.snapshot(status: .ready, listeners: [.listener(port: 8123)]))

    let object = try Self.singleTraceObject(in: sink)
    let attributes = try #require(object["attributes"] as? [String: Any])
    #expect(object["name"] as? String == "ports.scan.refresh")
    #expect(object["status"] as? String == "succeeded")
    #expect(attributes["ports.request_id"] as? String == "trace-1")
    #expect(attributes["ports.generation"] as? Double == 9)
    #expect(attributes["ports.reason"] as? String == "context_changed")
    #expect(attributes["workspace.id"] as? String == "workspace-1")
    #expect(attributes["workspace.tab_id"] as? String == "tab-1")
    #expect(attributes["pane.id"] as? String == "pane-1")
    #expect(attributes["ports.local_cwd_source"] as? String == "local")
    #expect(
      attributes["ports.remote_process_capability_state"] as? String == "running/unavailable"
    )
    #expect(attributes["ports.listener_count"] as? Double == 1)
    #expect(String(describing: attributes).contains("/Users/example/project") == false)
  }

  @Test
  func commandFailuresUseSafeDomainEventWithoutRawOutputOrCommandLine() throws {
    let sink = InMemoryDiagnosticsTraceLineSink()
    let diagnostics = LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let span = diagnostics.startRefreshSpan(
      request: LocalPortRefreshRequest(requestID: LocalPortRequestID("failed"), refreshGeneration: 1, reason: .manual)
    )

    diagnostics.recordSnapshotDiagnostics(
      [
        LocalPortDiagnostic(
          code: .portsScanCommandFailed,
          message: "lsof -iTCP Authorization: Bearer raw-secret stderr line \(String(repeating: "x", count: 500))"
        )
      ],
      span: span,
      commandLabel: "lsof",
      timeout: 5,
      processCount: 2
    )
    diagnostics.finishRefreshSpan(
      span,
      snapshot: Self.snapshot(
        status: .failed,
        diagnostics: [LocalPortDiagnostic(code: .portsScanCommandFailed, message: "raw-secret")]
      )
    )

    let line = try #require(sink.lines.first)
    #expect(line.contains("ports.scan.command_failed"))
    #expect(line.contains("ports_scan_command_failed"))
    #expect(line.contains("lsof"))
    #expect(line.contains("raw-secret") == false)
    #expect(line.contains("-iTCP") == false)
    #expect(line.contains("stderr line") == false)
    #expect(line.contains("Authorization") == false)
  }

  @Test
  func metadataPartialAndCancelledDiagnosticsEmitDomainEvents() throws {
    let sink = InMemoryDiagnosticsTraceLineSink()
    let diagnostics = LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let span = diagnostics.startRefreshSpan(
      request: LocalPortRefreshRequest(requestID: LocalPortRequestID("events"), refreshGeneration: 1, reason: .manual)
    )

    diagnostics.recordSnapshotDiagnostics(
      [
        LocalPortDiagnostic(code: .portsMetadataPartial, message: "ps failed"),
        LocalPortDiagnostic(code: .portsScanCancelled, message: "cancelled"),
      ],
      span: span,
      commandLabel: "ps",
      timeout: 5,
      processCount: 1
    )
    diagnostics.finishRefreshSpan(span, snapshot: Self.snapshot(status: .cancelled))

    let eventNames = try Self.traceEventNames(in: sink)
    #expect(eventNames.contains("ports.scan.metadata_partial"))
    #expect(eventNames.contains("ports.scan.cancelled"))
  }

  @Test
  func staleResultDiscardedEventUsesReasonOnly() throws {
    let sink = InMemoryDiagnosticsTraceLineSink()
    let diagnostics = LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue))
    let span = diagnostics.startRefreshSpan(
      request: LocalPortRefreshRequest(requestID: LocalPortRequestID("stale"), refreshGeneration: 1, reason: .manual)
    )

    diagnostics.recordStaleResultDiscarded(span: span, reason: "generation_mismatch")
    span.finish(status: .cancelled)

    let line = try #require(sink.lines.first)
    #expect(line.contains("ports.scan.stale_result_discarded"))
    #expect(line.contains("generation_mismatch"))
    #expect(line.contains("stderr") == false)
  }

  private static func singleTraceObject(in sink: InMemoryDiagnosticsTraceLineSink) throws -> [String: Any] {
    let line = try #require(sink.lines.first)
    return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  private static func traceEventNames(in sink: InMemoryDiagnosticsTraceLineSink) throws -> [String] {
    try sink.lines.flatMap { line in
      let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      return ((object["events"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    }
  }

  private static func snapshot(
    status: LocalPortScanStatus,
    listeners: [LocalPortListener] = [],
    diagnostics: [LocalPortDiagnostic] = []
  ) -> LocalPortSnapshot {
    LocalPortSnapshot(status: status, listeners: listeners, diagnostics: diagnostics)
  }
}

private final class InMemoryDiagnosticsTraceLineSink: @unchecked Sendable {
  private var storedLines: [String] = []
  private let lock = NSLock()

  func enqueue(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }
}

private extension LocalPortListener {
  static func listener(port: Int) -> LocalPortListener {
    LocalPortListener(
      port: port,
      endpoints: [LocalPortEndpoint(address: "127.0.0.1", scope: .loopback)],
      process: LocalPortProcessMetadata(pid: port, lsofCommandName: "server")
    )
  }
}
