import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
@Suite("SSHStartupProjectionSwiftPMTests")
struct SSHStartupProjectionSwiftPMTests {
  @Test func helperReadySchedulesDeadlineAndOnlyAuthenticatedCWDCanRecover() throws {
    let adapter = CWDRecordingTerminalAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    let runtime = CWDRecordingCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let start = try #require(runtime.starts.first)
    registry.applySSHRemoteCapabilitySnapshot(try ready(start))
    let initial = try #require(registry.sshStartupProgress(for: request.paneContentID))
    #expect(initial.phase == .running(.enablingDirectoryTracking))
    #expect(!initial.completedStages.contains(.installingIntegration))
    #expect(registry.sshStartupDeadlineTasks[request.paneContentID] != nil)
    registry.applySSHStartupEvent(
      .activationDeadline, for: request.paneContentID,
      at: try #require(initial.helperReadyAt).addingTimeInterval(31))
    #expect(
      registry.sshStartupProgress(for: request.paneContentID)?.phase == .directoryTrackingInactive)
    #expect(registry.sshStartupDeadlineTasks[request.paneContentID] == nil)
    let report = try #require(
      SSHRemoteCWDReducer.reduce(
        nil,
        event: SSHRemoteCWDReducerEvent(
          authentication: .authenticated,
          report: SSHRemoteCWDReportInput(
            reporterInstanceID: SSHRemoteCWDReporterInstanceID("reporter"),
            reportSequence: 0, shell: .bash, path: "/reported"),
          paneContentID: start.paneContentID, processGeneration: start.processGeneration,
          capabilityConnectionGeneration: start.generation, remoteCapabilitySessionID: "session",
          launchIdentity: start.launchIdentity)
      ).state?.snapshot)
    let binding = try #require(registry.sshRemoteCWDBindings[start.paneContentID])
    for authentic in [false, true] {
      let transition = SSHRemoteCWDStoreTransition(
        revision: 1, paneContentID: start.paneContentID,
        processGeneration: start.processGeneration, capabilityGeneration: start.generation,
        remoteCapabilitySessionID: "session",
        channel: authentic ? start.channel : SSHRemoteCWDChannel(),
        launchIdentity: start.launchIdentity, snapshot: report, diagnostic: .accepted)
      registry.applySSHRemoteCWDSnapshot(
        transition, paneContentID: start.paneContentID,
        binding: binding, generation: start.generation)
      #expect(
        registry.sshStartupProgress(for: start.paneContentID)?.phase
          == (authentic ? .ready : .directoryTrackingInactive))
    }
    registry.clearSSHRemoteCWD(for: start.paneContentID)
    #expect(
      registry.sshStartupProgress(for: start.paneContentID)?.phase == .directoryTrackingInactive)
    adapter.reportProcessEvidence(
      start.paneContentID, generation: start.processGeneration,
      evidence: .exited(status: .exited(code: 0), runtimeDurationNanos: 1))
    #expect(
      registry.sshStartupProgress(for: start.paneContentID)?.phase == .stopped(.connectionEnded))
  }

  @Test func diagnosticInstallationIsConditionalAndReplacementRejectsStaleCallbacks() throws {
    let registry = TerminalRuntimeRegistry(
      adapter: CWDRecordingTerminalAdapter(),
      sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime())
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let initial = try #require(registry.sshStartupProgress(for: request.paneContentID))
    let generation = try #require(initial.capabilityGeneration)
    let installing = SSHRemoteCapabilityDiagnosticEvent(
      operation: .uploadHelper, role: .upload,
      state: .bootstrapping, result: .started)
    registry.recordSSHRemoteCapabilityDiagnostic(
      installing, paneContentID: request.paneContentID, generation: generation)
    #expect(
      registry.sshStartupProgress(for: request.paneContentID)?.phase
        == .running(.installingIntegration))
    #expect(registry.replaceSSHRemoteCapability(for: request.paneContentID))
    let replacement = try #require(registry.sshStartupProgress(for: request.paneContentID))
    #expect(replacement.capabilityGeneration != generation)
    #expect(replacement.completedStages.isEmpty)
    #expect(replacement.helperReadyAt == nil)
    registry.recordSSHRemoteCapabilityDiagnostic(
      installing, paneContentID: request.paneContentID, generation: generation)
    #expect(registry.sshStartupProgress(for: request.paneContentID) == replacement)
  }

  @Test func manualSSHHasNoStartupProjection() throws {
    let registry = TerminalRuntimeRegistry(
      adapter: CWDRecordingTerminalAdapter(),
      sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime())
    let request = try request(manual: true)
    _ = registry.prepareSSHTerminal(request)
    #expect(registry.sshStartupProgress(for: request.paneContentID) == nil)
  }

  private func request(manual: Bool = false) throws -> SSHTerminalPreparationRequest {
    let identity: SSHPaneLaunchIdentity =
      manual
      ? .manual(SSHHostIntent(rawHost: "example.com"))
      : try SSHPaneLaunchIdentity(
        profile: SSHProfile(
          displayName: "Example", address: "example.com", createdAt: Date(), updatedAt: Date()))
    return SSHTerminalPreparationRequest(
      workspaceTabID: "workspace", paneContentID: "progress", paneIndex: 0,
      launchIdentity: identity, argv: try SSHArgvBuilder().buildInvocation(for: identity))
  }

  private func ready(_ start: CWDRecordingCapabilityRuntime.Start) throws
    -> SSHRemoteCapabilitySnapshot
  {
    var snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: start.paneContentID, generation: start.generation)
    let events: [SSHRemoteCapabilityEvent] = [
      .evaluationStarted(paneContentID: start.paneContentID, generation: start.generation),
      .probeStarted(paneContentID: start.paneContentID, generation: start.generation),
      .bootstrapStarted(paneContentID: start.paneContentID, generation: start.generation),
      .helperStartBegan(paneContentID: start.paneContentID, generation: start.generation),
      .becameReady(
        paneContentID: start.paneContentID, generation: start.generation, sessionID: "session",
        summary: try SSHRemoteCapabilitySessionSummary(
          protocolCategory: .version1,
          helperVersionCategory: .bundledCompatible, capabilities: [.control, .filesystemTransport])
      ),
    ]
    for event in events {
      snapshot = try #require(SSHRemoteCapabilityReducer.reduce(snapshot, event: event))
    }
    return snapshot
  }
}
