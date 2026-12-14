import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct RemoteToolDiagnosticsSwiftPMTests {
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
}
