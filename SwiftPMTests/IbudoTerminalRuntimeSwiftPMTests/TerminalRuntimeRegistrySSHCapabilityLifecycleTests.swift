import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeRegistrySSHCapabilityLifecycleTests {
  @Test func acceptedSSHLaunchStartsCapabilityAndReplacementEndsOldGenerationFirst() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let capabilityRuntime = RecordingSSHRemoteCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: capabilityRuntime
    )
    let request = sshLaunchRequest(paneContentID: "ssh-capability-replacement")

    _ = registry.prepareSSHTerminal(request)
    let firstGeneration = try #require(
      registry.sshRemoteCapabilitySnapshot(
        for: request.paneContentID
      )?.generation)
    registry.destroy(request.paneContentID)
    _ = registry.prepareSSHTerminal(request)
    let secondGeneration = try #require(
      registry.sshRemoteCapabilitySnapshot(
        for: request.paneContentID
      )?.generation)

    #expect(firstGeneration != secondGeneration)
    #expect(capabilityRuntime.events.count == 3)
    #expect(capabilityRuntime.events[0] == .started(firstGeneration))
    #expect(capabilityRuntime.events[1] == .ended(firstGeneration))
    #expect(capabilityRuntime.events[2] == .started(secondGeneration))
  }

  @Test func terminalExitSynchronouslyEndsCapabilityWithoutChangingTerminalRouting() throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let capabilityRuntime = RecordingSSHRemoteCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: capabilityRuntime
    )
    let request = sshLaunchRequest(paneContentID: "ssh-capability-exit")

    _ = registry.prepareSSHTerminal(request)
    let generation = try #require(
      registry.sshRemoteCapabilitySnapshot(
        for: request.paneContentID
      )?.generation)
    registry.processExited(
      request.paneContentID,
      status: TerminalProcessExitStatus.exited(code: 0)
    )

    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .ended)
    #expect(capabilityRuntime.events.last == .ended(generation))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .destroyed)
  }

  @Test func staleCapabilityProjectionCannotReplaceCurrentGeneration() async throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let capabilityRuntime = RecordingSSHRemoteCapabilityRuntime()
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: capabilityRuntime
    )
    let request = sshLaunchRequest(paneContentID: "ssh-capability-stale")

    _ = registry.prepareSSHTerminal(request)
    let firstStart = try #require(capabilityRuntime.starts.first)
    let firstGeneration = firstStart.generation
    capabilityRuntime.publish(
      SSHRemoteCapabilitySnapshot(
        paneContentID: request.paneContentID, generation: firstGeneration),
      state: .ready
    )
    for _ in 0..<20 {
      if registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID
        == firstStart.sessionID
      {
        break
      }
      await Task.yield()
    }
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID
        == firstStart.sessionID)
    registry.destroy(request.paneContentID)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID == nil)
    _ = registry.prepareSSHTerminal(request)
    let secondStart = try #require(capabilityRuntime.starts.last)
    let secondGeneration = secondStart.generation

    capabilityRuntime.publish(
      SSHRemoteCapabilitySnapshot(
        paneContentID: request.paneContentID, generation: firstGeneration),
      state: .ready
    )
    capabilityRuntime.publishEnded(firstGeneration)

    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation
        == secondGeneration)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .notStarted)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID == nil)

    capabilityRuntime.publish(
      SSHRemoteCapabilitySnapshot(
        paneContentID: request.paneContentID, generation: secondGeneration),
      state: .ready
    )
    for _ in 0..<20 {
      if registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID
        == secondStart.sessionID
      {
        break
      }
      await Task.yield()
    }
    capabilityRuntime.publish(
      SSHRemoteCapabilitySnapshot(
        paneContentID: request.paneContentID, generation: firstGeneration),
      state: .ready
    )
    capabilityRuntime.publishEnded(firstGeneration)

    #expect(firstStart.sessionID != secondStart.sessionID)
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID
        == secondStart.sessionID)
  }

  @Test func ownedEndEmitsExactlyOneEndedTraceAndRejectsStaleDiagnostics() async throws {
    let adapter = RecordingProcessEvidenceSSHTerminalRuntimeAdapter()
    let capabilityRuntime = RecordingSSHRemoteCapabilityRuntime()
    var traces: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: capabilityRuntime,
      traceRecorder: { traces.append($0) }
    )
    let request = sshLaunchRequest(paneContentID: "ssh-capability-ended-trace")

    _ = registry.prepareSSHTerminal(request)
    let start = try #require(capabilityRuntime.starts.first)
    registry.destroy(request.paneContentID)
    start.diagnosticHandler(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .sessionTransition,
        role: nil,
        state: .ended,
        result: .ended
      ))
    for _ in 0..<20 { await Task.yield() }

    let endedTraces = traces.filter {
      $0.name == "terminal.ssh.remote_capability_operation"
        && $0.metadataAttributes["ssh_capability_state"] == "ended"
    }
    #expect(endedTraces.count == 1)
    #expect(endedTraces.first?.metadataAttributes["ssh_capability_result"] == "ended")
  }
}
