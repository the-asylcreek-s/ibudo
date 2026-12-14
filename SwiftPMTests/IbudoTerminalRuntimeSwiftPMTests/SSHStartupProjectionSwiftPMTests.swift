import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
@Suite("SSHStartupProjectionSwiftPMTests")
struct SSHStartupProjectionSwiftPMTests {
  @Test func managedConnectionProjectsOwnerStartupPhases() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "progress")
    _ = registry.prepareManagedSSHTerminal(request)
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
      try registry.applyManagedSSH(state, for: request, helper: helper)
      #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase == expected)
    }
  }

  @Test func managedStatesSeparateADeadHelperFromADeadConnection() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "attention")
    _ = registry.prepareManagedSSHTerminal(request)
    let readyHelper = #","helper":{"generation":"helper","sessionID":"session","state":"ready","capabilities":["control","filesystem.transport"]}"#
    let degradedHelper = #","helper":{"generation":"helper","sessionID":"session","state":"degraded"}"#
    let cases: [(state: String, helper: String, attention: SSHConnectionAttention?, over: Bool)] = [
      ("authenticating", "", .connecting, false),
      ("connected", readyHelper, nil, false),
      ("connected", degradedHelper, .helperDown, false),
      ("failed", "", .lost, true),
      ("lost", "", .lost, true),
    ]
    for (state, helper, attention, over) in cases {
      try registry.applyManagedSSH(state, for: request, helper: helper)
      let progress = try #require(registry.sshStartupProgress(for: request.paneContentID))
      #expect(progress.attention == attention)
      #expect(progress.connectionIsOver == over)
    }
  }

  @Test func managedSecretPurposesFollowOwnerConnectionState() throws {
    let adapter = RecordingManagedSSHTerminalRuntimeAdapter()
    adapter.prepareResult = .running("managed-secret")
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = managedSSHRequest(paneContentID: "managed-secret")
    let resource = request.resource
    let paneID = request.paneContentID
    _ = registry.prepareManagedSSHTerminal(request)
    let generation = SSHProcessGeneration(managed: resource)
    let allowed: [(state: String, purposes: Set<SSHCredentialPurpose>)] = [
      ("accepted", []),
      ("starting", []),
      ("authenticating", [.loginPassword, .privateKeyPassphrase]),
      ("connected", [.administratorPassword]),
      ("failed", []),
    ]
    for (state, purposes) in allowed {
      let snapshot = try managedSSHSnapshot(state, resource: resource)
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
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "progress")
    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request, helper: Self.readyHelperWithCWD)
    #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase == .ready)

    try registry.applyManagedSSH(state, for: request, exitCode: 130)

    #expect(registry.sshStartupProgress(for: request.paneContentID)?.canReconnect == (state != "disconnecting"))
    #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase != .ready)
  }

  @Test func unavailableManagedOwnerClearsReadyProgressWithoutInventingProcessExit() throws {
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: RecordingManagedSSHTerminalRuntimeAdapter(), traceRecorder: { traces.append($0) })
    let request = managedSSHRequest(paneContentID: "progress")
    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request, helper: Self.readyHelperWithCWD)
    #expect(registry.sshStartupProgress(for: request.paneContentID)?.phase == .ready)

    registry.clearManagedSSHProjection(for: request.paneContentID)

    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .notStarted)
    #expect(registry.sshRemoteCWDSnapshot(for: request.paneContentID) == nil)
    #expect(registry.sshProcessSnapshot(for: request.paneContentID)?.state == .running)
    #expect(
      !traces.contains { $0.metadataAttributes["ssh_process_state"] == "exited" })
    let traceCount = traces.count
    registry.clearManagedSSHProjection(for: request.paneContentID)
    #expect(traces.count == traceCount)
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

  private static let readyHelperWithCWD = """
    ,"helper":{"generation":"helper","sessionID":"session","state":"ready",
    "capabilities":["control","filesystem.transport"],
    "cwd":{"method":"shell.cwd.report","configurationGeneration":1,"reporterInstanceID":"reporter",
    "reportSequence":1,"shell":"bash","path":"/remote"}}
    """
}
