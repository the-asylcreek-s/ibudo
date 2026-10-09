import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct RemoteToolDiagnosticsSwiftPMTests {
  private let now = Date(timeIntervalSince1970: 100)

  @Test func snapshotChangesEmitAccurateBoundedLifecycleOperations() {
    var lifecycle = RemoteToolDiagnosticLifecycle()
    let first = snapshot(path: "/private/first")
    let added = lifecycle.snapshotEvents(previous: nil, current: first, now: now)
    #expect(added.map(\.operation) == [.registrationAdded])
    let updated = lifecycle.snapshotEvents(
      previous: first, current: snapshot(path: "/private/second"),
      now: now.addingTimeInterval(1))
    #expect(updated.map(\.operation) == [.contextUpdated])
    let refreshed = lifecycle.snapshotEvents(previous: first, current: first, now: now)
    #expect(refreshed.map(\.operation) == [.snapshotRefreshed])
    for offset in 1..<30 {
      let suppressed = lifecycle.snapshotEvents(
        previous: first, current: first,
        now: now.addingTimeInterval(Double(offset)))
      #expect(suppressed.isEmpty)
    }
    let nextRefresh = lifecycle.snapshotEvents(
      previous: first, current: first,
      now: now.addingTimeInterval(30))
    #expect(nextRefresh.map(\.operation) == [.snapshotRefreshed])
    let empty = RemoteToolProviderSnapshot(
      address: first.address, revision: 2, registrations: [], receivedAt: now)
    let removed = lifecycle.snapshotEvents(previous: first, current: empty, now: now)
    #expect(removed.map(\.operation) == [.registrationRemoved])
    let serialized = added.flatMap { $0.attributes.values }.joined(separator: " ")
    #expect(!serialized.contains("private"))
  }

  @Test func malformedTrafficSamplingKeepsDifferentFailureReasonsVisible() {
    var lifecycle = RemoteToolDiagnosticLifecycle()
    let malformed = RemoteToolBridgeDiagnosticEvent(
      operation: .snapshotRejected,
      result: .rejected, reason: .malformedSnapshot)
    let first = lifecycle.admit(malformed, now: now)
    #expect(first)
    for _ in 0..<1000 {
      let repeated = lifecycle.admit(malformed, now: now)
      #expect(!repeated)
    }
    let distinctReason = lifecycle.admit(
      .init(
        operation: .snapshotRejected,
        result: .rejected, reason: .staleSnapshot), now: now)
    #expect(distinctReason)
    let nextInterval = lifecycle.admit(malformed, now: now.addingTimeInterval(1))
    #expect(nextInterval)
  }

  @Test func diagnosticAttributesClampCountsDurationsAndContainOnlyTypedFields() {
    let event = RemoteToolBridgeDiagnosticEvent(
      operation: .openNvim, result: .succeeded,
      reason: .actionCompleted, toolKind: .nvim, count: Int.max, durationMilliseconds: Int.max)
    #expect(event.count == 32)
    #expect(event.durationMilliseconds == 300_000)
    #expect(
      Set(event.attributes.keys) == [
        "remote_tool_operation", "remote_tool_result", "diagnostic.code",
        "remote_tool_kind", "remote_tool_count", "remote_tool_duration_ms",
      ])
    let negative = RemoteToolBridgeDiagnosticEvent(
      operation: .invalidate,
      result: .invalidated, count: -1, durationMilliseconds: -1)
    #expect(negative.count == 0)
    #expect(negative.durationMilliseconds == 0)
  }

  @MainActor @Test func registryTraceOmitsPaneWorkspaceAndProviderSecretsAndRejectsStaleEmission()
    throws
  {
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingTerminalRuntimeAdapter(), traceRecorder: { traces.append($0) })
    let pane: PaneContentID = "PRIVATE_PANE_ID"
    let generation = SSHCapabilityConnectionGeneration()
    registry.sshRemoteCapabilityGenerations[pane] = generation
    let event = RemoteToolBridgeDiagnosticEvent(
      operation: .invalidate,
      result: .invalidated, reason: .heartbeatExpired, count: 1)
    registry.recordRemoteToolDiagnostic(
      event, paneContentID: pane, generation: SSHCapabilityConnectionGeneration())
    #expect(traces.isEmpty)
    registry.recordRemoteToolDiagnostic(event, paneContentID: pane, generation: generation)
    let trace = try #require(traces.first)
    #expect(trace.name == "terminal.ssh.remote_tool_operation")
    #expect(trace.workspaceTabID == nil)
    #expect(trace.requestedCWD == nil && trace.reportedCWD == nil && trace.effectiveCWD == nil)
    #expect(!trace.attributes.values.contains(where: { $0.contains("PRIVATE") }))
    #expect(trace.metadataAttributes["diagnostic.code"] == "heartbeat_expired")
  }

  @MainActor @Test func commentCompletionSurvivesRemovedConnectionGeneration() {
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingTerminalRuntimeAdapter(), traceRecorder: { traces.append($0) })
    let generation = SSHCapabilityConnectionGeneration()
    registry.recordRemoteToolDiagnostic(
      .init(operation: .nvimComment, result: .unavailable, reason: .acknowledgementFailed,
            requestID: "pending-comment"),
      paneContentID: "origin-pane", generation: generation)
    #expect(traces.count == 1)
    #expect(traces.first?.paneContentID == "origin-pane")
    #expect(traces.first?.metadataAttributes["request.id"] == "pending-comment")
  }

  @Test func storeEmitsActionFailureDurationAndDistinctInvalidationCauses() async throws {
    let recorder = RemoteToolDiagnosticRecorder()
    let generation = SSHCapabilityConnectionGeneration()
    let store = SSHRemoteCapabilityStore(
      paneContentID: "PRIVATE_PANE_ID", generation: generation,
      primary: transport(.primary, generation: generation),
      filesystem: transport(.filesystem, generation: generation),
      remoteToolDiagnosticHandler: { recorder.record($0) })
    let registration = try #require(snapshot(path: "/PRIVATE_PATH").registrations.first)
    await #expect(throws: RemoteToolBridgeError.unavailable) {
      try await store.performRemoteToolAction(
        RemoteToolActionRequest(
          registration: registration,
          method: .openNvim, absoluteRemotePath: "/PRIVATE_PATH"))
    }
    await store.ingressUnavailable()
    await store.requiredTransportLost(.primary, diagnostic: .malformedFrame)
    await store.end()
    let events = recorder.events
    let action = try #require(events.first(where: { $0.operation == .openNvim }))
    #expect(action.result == .rejected)
    #expect(action.reason == .unavailable)
    #expect(action.durationMilliseconds != nil)
    #expect(
      events.filter { $0.operation == .invalidate }.compactMap(\.reason)
        == [.ingressUnavailable, .transportLost, .owningEnded])
    #expect(!events.flatMap { $0.attributes.values }.joined(separator: " ").contains("PRIVATE"))
  }

  private func snapshot(path: String) -> RemoteToolProviderSnapshot {
    let address = RemoteToolSessionAddress(
      remoteCapabilitySessionID: "PRIVATE_SESSION",
      paneContentID: "PRIVATE_PANE", connectionGeneration: "PRIVATE_CONNECTION")
    let registration = RemoteToolRegistration(
      address: RemoteToolContextAddress(
        session: address,
        toolKind: .nvim, toolInstanceID: "PRIVATE_INSTANCE", toolGeneration: 1),
      registrationID: "PRIVATE_REGISTRATION", registrationGeneration: 1,
      capabilityID: "PRIVATE_CAPABILITY",
      cwd: path, capabilities: ["nvim.open"], currentFile: path, buffers: [path])
    return RemoteToolProviderSnapshot(
      address: address, revision: 1, registrations: [registration], receivedAt: now)
  }

  private func transport(
    _ role: RemoteCapabilityTransport, generation: SSHCapabilityConnectionGeneration
  )
    -> SSHRemoteCapabilityProtocolTransport
  {
    SSHRemoteCapabilityProtocolTransport(
      paneContentID: "PRIVATE_PANE_ID", generation: generation,
      transport: role, platform: .linuxAMD64, buildDigest: String(repeating: "a", count: 64),
      io: RemoteToolDiagnosticIO(role: role == .primary ? .primary : .filesystem))
  }
}

private final class RemoteToolDiagnosticRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [RemoteToolBridgeDiagnosticEvent] = []
  var events: [RemoteToolBridgeDiagnosticEvent] { lock.withLock { storage } }
  func record(_ event: RemoteToolBridgeDiagnosticEvent) { lock.withLock { storage.append(event) } }
}

private final class RemoteToolDiagnosticIO: SSHRemoteHelperStreamingHandle, Sendable {
  let role: SSHCapabilityProcessRole
  var processID: Int32 { role == .primary ? 101 : 202 }
  var processGroupID: Int32 { processID }
  init(role: SSHCapabilityProcessRole) { self.role = role }
  func write(_ data: Data) async throws {}
  func read(maxBytes: Int) async throws -> Data? { nil }
  func acceptHandshake() async -> Bool { true }
  func closeStdin() async {}
  func waitUntilExit(before deadline: ContinuousClock.Instant) async -> Bool { true }
  func cancel() {}
  func wait() async -> SSHCapabilityProcessResult {
    SSHCapabilityProcessResult(
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "PRIVATE_PANE_ID",
        generation: SSHCapabilityConnectionGeneration(), role: role), stdout: Data(),
      stderr: Data(), exitCode: 0,
      timedOut: false, cancelled: false, stdoutTruncated: false, stderrTruncated: false,
      processID: processID, processGroupID: processGroupID, wasReaped: true,
      processGroupTerminated: true)
  }
}
