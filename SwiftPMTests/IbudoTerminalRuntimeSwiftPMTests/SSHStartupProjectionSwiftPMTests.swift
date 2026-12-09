import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import Testing

extension CWDRecordingTerminalAdapter: ManagedSSHTerminalRuntimeAdapter {
  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }
}

@MainActor
@Suite("SSHStartupProjectionSwiftPMTests")
struct SSHStartupProjectionSwiftPMTests {
  @Test func managedConnectionProjectsOwnerStartupPhases() throws {
    let registry = TerminalRuntimeRegistry(
      adapter: CWDRecordingTerminalAdapter(),
      sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime())
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let readyHelper = """
      "generation":"helper","sessionID":"session","state":"ready",
      "capabilities":["control","filesystem.transport"]
      """
    let cwd = """
      "method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter",
      "reportSequence":1,"shell":"bash","path":"/remote"
      """
    let phases: [(state: String, helper: String, expected: SSHStartupPhase)] = [
      ("accepted", "", .running(.connecting)),
      ("starting", "", .running(.connecting)),
      ("authenticating", "", .running(.authenticating)),
      ("connected", "", .running(.startingServices)),
      ("connected", #","helper":{"generation":"helper","sessionID":"session","state":"bootstrapping"}"#,
        .running(.startingServices)),
      ("connected", ",\"helper\":{\(readyHelper)}", .ready),
      ("connected", ",\"helper\":{\(readyHelper),\"cwd\":{\(cwd)}}", .ready),
      ("failed", "", .stopped(.connectionFailed)),
      ("lost", "", .stopped(.connectionLost)),
    ]
    for (state, helper, expected) in phases {
      let snapshot = try JSONDecoder().decode(
        ServerSSHConnectionSnapshot.self,
        from: Data(
          """
          {"resource":{"owner":{"serverID":"owner","epoch":"epoch"},"connectionID":"connection",
          "generation":"generation","terminalID":"terminal","profileID":"profile","profileRevision":1},
          "state":"\(state)","closed":false\(helper)}
          """.utf8))
      registry.sshRemoteCWDBindings[request.paneContentID]?.managedResource = snapshot.resource
      registry.applyManagedSSHConnection(snapshot, for: request.paneContentID)
      #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase == expected)
    }
  }

  @Test func managedSecretPurposesFollowOwnerConnectionState() throws {
    let registry = TerminalRuntimeRegistry(adapter: CWDRecordingTerminalAdapter())
    let resource = try JSONDecoder().decode(
      ServerSSHConnectionResource.self,
      from: Data(
        """
        {"owner":{"serverID":"owner","epoch":"epoch"},"connectionID":"connection",
        "generation":"generation","terminalID":"terminal","profileID":"profile","profileRevision":1}
        """.utf8))
    let identity = try SSHPaneLaunchIdentity(
      profile: SSHProfile(
        displayName: "Example", address: "example.com", createdAt: Date(), updatedAt: Date()))
    let paneID: PaneContentID = "managed-secret"
    _ = registry.prepareManagedSSHTerminal(
      ManagedSSHTerminalPreparationRequest(
        workspaceTabID: "workspace", paneContentID: paneID, paneIndex: 0,
        launchIdentity: identity, resource: resource, effectiveConfiguration: nil))
    let generation = SSHProcessGeneration(managed: resource)
    let allowed: [(state: String, purposes: Set<SSHCredentialPurpose>)] = [
      ("accepted", []),
      ("starting", []),
      ("authenticating", [.loginPassword, .privateKeyPassphrase]),
      ("connected", [.administratorPassword]),
      ("failed", []),
    ]
    for (state, purposes) in allowed {
      let snapshot = try JSONDecoder().decode(
        ServerSSHConnectionSnapshot.self,
        from: Data(
          """
          {"resource":{"owner":{"serverID":"owner","epoch":"epoch"},"connectionID":"connection",
          "generation":"generation","terminalID":"terminal","profileID":"profile","profileRevision":1},
          "state":"\(state)","closed":false}
          """.utf8))
      registry.applyManagedSSHConnection(snapshot, for: paneID)
      for purpose in SSHCredentialPurpose.allCases {
        #expect(
          registry.managedSSHSecretResource(
            to: paneID, expectedGeneration: generation, purpose: purpose)
            == (purposes.contains(purpose) ? resource : nil),
          "\(state) \(purpose)")
      }
      if state == "authenticating" {
        #expect(
          registry.managedSSHSecretResource(
            to: paneID, expectedGeneration: SSHProcessGeneration(), purpose: .loginPassword) == nil)
      }
    }
  }

  @Test(arguments: ["disconnecting", "disconnected", "failed", "lost"])
  func managedCloseDoesNotEmitUnavailableWarning(state: String) throws {
    let adapter = CWDRecordingTerminalAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    let registry = TerminalRuntimeRegistry(
      adapter: adapter, sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime())
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let snapshot = try JSONDecoder().decode(
      ServerSSHConnectionSnapshot.self,
      from: Data(
        """
        {"resource":{"owner":{"serverID":"owner","epoch":"epoch"},"connectionID":"connection",
        "generation":"generation","terminalID":"terminal","profileID":"profile","profileRevision":1},
        "state":"\(state)","closed":\(state == "disconnecting" || state == "disconnected"),"exitCode":130}
        """.utf8))
    registry.sshRemoteCWDBindings[request.paneContentID]?.managedResource = snapshot.resource
    registry.applySSHStartupEvent(.helperReady, for: request.paneContentID)
    registry.applySSHStartupEvent(.directoryTrackingAccepted, for: request.paneContentID)
    registry.applyManagedSSHConnection(snapshot, for: request.paneContentID)
    #expect(registry.sshStartupProgress(for: request.paneContentID)?.canReconnect == (state != "disconnecting"))
    #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase != .ready)
  }

  @Test func unavailableManagedOwnerClearsReadyProgressWithoutInventingProcessExit() throws {
    let adapter = CWDRecordingTerminalAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: adapter, sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime(),
      traceRecorder: { traces.append($0) })
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    registry.applySSHStartupEvent(.helperReady, for: request.paneContentID)
    registry.applySSHStartupEvent(.directoryTrackingAccepted, for: request.paneContentID)
    #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase == .ready)

    registry.clearManagedSSHProjection(for: request.paneContentID)
    #expect(
      registry.sshStartupProgress(for: request.paneContentID)?.phase
        == .stopped(.remoteServicesUnavailable(nil)))
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
    #expect(
      traces.last { $0.name == "terminal.ssh.startup_transition" }?
        .metadataAttributes["ssh_startup_reason"] == "remote_services_unavailable")
    let traceCount = traces.count
    registry.clearManagedSSHProjection(for: request.paneContentID)
    #expect(traces.count == traceCount)
  }

  @Test func helperReadySchedulesDeadlineAndOnlyAuthenticatedCWDCanRecover() throws {
    let adapter = CWDRecordingTerminalAdapter()
    adapter.evidenceDuringPrepare = .execSucceeded
    let runtime = CWDRecordingCapabilityRuntime()
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: adapter, sshRemoteCapabilityRuntime: runtime,
      traceRecorder: { traces.append($0) })
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let start = try #require(runtime.starts.first)
    #expect(traces.filter { $0.name == "terminal.ssh.startup_transition" }.count == 1)
    registry.applySSHRemoteCapabilitySnapshot(try ready(start))
    let initial = try #require(registry.sshStartupProgress(for: request.paneContentID))
    #expect(initial.phase == .running(.enablingDirectoryTracking))
    let readyTraceCount = traces.count
    registry.applySSHStartupEvent(.helperReady, for: request.paneContentID)
    #expect(traces.count == readyTraceCount)
    #expect(!initial.completedStages.contains(.installingIntegration))
    #expect(registry.sshStartupDeadlineTasks[request.paneContentID] != nil)
    registry.applySSHStartupEvent(
      .activationDeadline, for: request.paneContentID,
      at: try #require(initial.helperReadyAt).addingTimeInterval(31))
    #expect(
      registry.sshStartupProgress(for: request.paneContentID)?.phase == .directoryTrackingInactive)
    #expect(registry.sshStartupDeadlineTasks[request.paneContentID] == nil)
    let timeout = try #require(traces.last { $0.name == "terminal.ssh.startup_transition" })
    #expect(timeout.metadataAttributes["ssh_startup_reason"] == "activation_timeout")
    #expect(timeout.metadataAttributes["ssh_startup_phase"] == "directory_tracking_inactive")
    #expect(try #require(Int(timeout.metadataAttributes["ssh_startup_elapsed_ms"] ?? "")) >= 31_000)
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
    let transitions = traces.filter { $0.name == "terminal.ssh.startup_transition" }
    #expect(transitions.filter { $0.metadataAttributes["ssh_startup_phase"] == "ready" }.count == 1)
    #expect(
      transitions.last?.metadataAttributes["ssh_startup_reason"] == "directory_tracking_accepted")
    registry.clearSSHRemoteCWD(for: start.paneContentID)
    #expect(
      registry.sshStartupProgress(for: start.paneContentID)?.phase == .directoryTrackingInactive)
    #expect(
      traces.last { $0.name == "terminal.ssh.startup_transition" }?
        .metadataAttributes["ssh_startup_reason"] == "directory_tracking_cleared")
    adapter.reportProcessEvidence(
      start.paneContentID, generation: start.processGeneration,
      evidence: .exited(status: .exited(code: 0), runtimeDurationNanos: 1))
    #expect(
      registry.sshStartupProgress(for: start.paneContentID)?.phase == .stopped(.connectionEnded))
    #expect(
      traces.last { $0.name == "terminal.ssh.startup_transition" }?
        .metadataAttributes["ssh_startup_reason"] == "connection_ended")
  }

  @Test func diagnosticInstallationIsConditionalAndReplacementRejectsStaleCallbacks() throws {
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: CWDRecordingTerminalAdapter(),
      sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime(),
      traceRecorder: { traces.append($0) })
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let initial = try #require(registry.sshStartupProgress(for: request.paneContentID))
    let generation = try #require(initial.capabilityGeneration)
    let installing = SSHRemoteCapabilityDiagnosticEvent(
      operation: .installShellIntegration, role: .bootstrap,
      state: .bootstrapping, result: .started)
    registry.recordSSHRemoteCapabilityDiagnostic(
      installing, paneContentID: request.paneContentID, generation: generation)
    #expect(
      registry.sshStartupProgress(for: request.paneContentID)?.phase
        == .running(.installingIntegration))
    #expect(registry.replaceSSHRemoteCapability(for: request.paneContentID))
    let replacement = try #require(registry.sshStartupProgress(for: request.paneContentID))
    #expect(replacement.capabilityGeneration != generation)
    #expect(replacement.startedAt == initial.startedAt)
    #expect(replacement.settledAt == nil)
    #expect(replacement.completedStages.isEmpty)
    #expect(replacement.helperReadyAt == nil)
    let countBeforeStaleCallback = traces.count
    #expect(
      traces.last { $0.name == "terminal.ssh.startup_transition" }?
        .metadataAttributes["ssh_startup_reason"] == "capability_restarted")
    registry.recordSSHRemoteCapabilityDiagnostic(
      installing, paneContentID: request.paneContentID, generation: generation)
    #expect(registry.sshStartupProgress(for: request.paneContentID) == replacement)
    #expect(traces.count == countBeforeStaleCallback)
  }

  @Test func helperReplacementKeepsCompletedConnectionDuration() throws {
    let registry = TerminalRuntimeRegistry(
      adapter: CWDRecordingTerminalAdapter(),
      sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime())
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    let initial = try #require(registry.sshStartupProgress(for: request.paneContentID))
    registry.applySSHStartupEvent(
      .helperReady, for: request.paneContentID, at: initial.startedAt.addingTimeInterval(2))
    registry.applySSHStartupEvent(
      .directoryTrackingAccepted, for: request.paneContentID,
      at: initial.startedAt.addingTimeInterval(3))
    #expect(registry.replaceSSHRemoteCapability(for: request.paneContentID))
    registry.applySSHStartupEvent(
      .helperReady, for: request.paneContentID, at: initial.startedAt.addingTimeInterval(20))
    registry.applySSHStartupEvent(
      .directoryTrackingAccepted, for: request.paneContentID,
      at: initial.startedAt.addingTimeInterval(21))
    registry.applySSHStartupEvent(
      .stopped(.connectionEnded), for: request.paneContentID,
      at: initial.startedAt.addingTimeInterval(30))
    let ended = try #require(registry.sshStartupProgress(for: request.paneContentID))
    #expect(ended.phase == .stopped(.connectionEnded))
    #expect(ended.startedAt == initial.startedAt)
    #expect(ended.elapsed(at: initial.startedAt.addingTimeInterval(40)) == 3)
  }

  @Test func shellReuseAndToolResultsAreReportedIndependently() throws {
    let registry = TerminalRuntimeRegistry(
      adapter: CWDRecordingTerminalAdapter(),
      sshRemoteCapabilityRuntime: CWDRecordingCapabilityRuntime())
    let request = try request()
    _ = registry.prepareSSHTerminal(request)
    registry.updateSSHStartupDiagnostic(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .bootstrapHelper, role: .bootstrap, state: .bootstrapping, result: .succeeded),
      for: request.paneContentID)
    #expect(
      registry.sshStartupProgress(for: request.paneContentID)?.completedStages.isEmpty == true)
    registry.updateSSHStartupDiagnostic(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .installShellIntegration, role: nil, state: .bootstrapping, result: .reused),
      for: request.paneContentID)
    let shell = try #require(registry.sshStartupProgress(for: request.paneContentID))
    #expect(shell.completedStages.contains(.installingIntegration))
    #expect(shell.toolIntegrationStatus == nil)
    for (result, status) in [
      (SSHRemoteCapabilityDiagnosticResult.started, SSHToolIntegrationStatus.installing),
      (.succeeded, .installed), (.reused, .reused), (.failed, .failed), (.cancelled, .failed),
    ] {
      registry.updateSSHStartupDiagnostic(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .installToolIntegrations, role: .bootstrap, state: .bootstrapping,
          result: result),
        for: request.paneContentID)
      let progress = try #require(registry.sshStartupProgress(for: request.paneContentID))
      #expect(progress.toolIntegrationStatus == status)
      #expect(progress.completedStages == shell.completedStages)
      #expect(progress.isRunning)
    }
  }

  @Test func elapsedTimeIsBounded() {
    let now = Date()
    let progress = SSHStartupProgress(
      paneContentID: "pane", processGeneration: SSHProcessGeneration(), startedAt: now)
    #expect(
      SSHStartupDiagnostic(
        progress: progress, reason: .started,
        at: now.addingTimeInterval(-1)
      ).elapsedMilliseconds == 0)
    #expect(
      SSHStartupDiagnostic(
        progress: progress, reason: .started,
        at: .distantFuture
      ).elapsedMilliseconds == 300_000)
  }

  private func request() throws -> SSHTerminalPreparationRequest {
    let identity: SSHPaneLaunchIdentity =
      try SSHPaneLaunchIdentity(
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
