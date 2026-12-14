@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeRegistrySSHCapabilityLifecycleTests {
  @Test func acceptedSSHLaunchStartsCapabilityAndReplacementEndsOldGenerationFirst() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "ssh-capability-replacement")
    let replacement = managedSSHRequest(
      paneContentID: request.paneContentID, generation: "generation-2")

    _ = registry.prepareManagedSSHTerminal(request)
    let firstGeneration = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)
    #expect(!firstGeneration.isEnded)
    registry.destroy(request.paneContentID)
    #expect(firstGeneration.isEnded)
    _ = registry.prepareManagedSSHTerminal(replacement)
    let secondGeneration = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)

    #expect(firstGeneration != secondGeneration)
    #expect(firstGeneration.isEnded)
    #expect(!secondGeneration.isEnded)
  }

  @Test func terminalExitSynchronouslyEndsCapabilityWithoutChangingTerminalRouting() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "ssh-capability-exit")

    _ = registry.prepareManagedSSHTerminal(request)
    let generation = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)
    registry.processExited(
      request.paneContentID,
      status: TerminalProcessExitStatus.exited(code: 0)
    )

    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .ended)
    #expect(generation.isEnded)
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .destroyed)
  }

  @Test func staleCapabilityProjectionCannotReplaceCurrentGeneration() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "ssh-capability-stale")
    let replacement = managedSSHRequest(
      paneContentID: request.paneContentID, generation: "generation-2")
    func helper(_ sessionID: String) -> String {
      """
      ,"helper":{"generation":"helper","sessionID":"\(sessionID)","state":"ready",
      "capabilities":["control","filesystem.transport"]}
      """
    }

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request, helper: helper("session-first"))
    let firstGeneration = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID == "session-first")
    registry.destroy(request.paneContentID)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID == nil)
    _ = registry.prepareManagedSSHTerminal(replacement)
    let secondGeneration = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)

    try registry.applyManagedSSH("connected", for: request, helper: helper("session-first"))

    #expect(firstGeneration != secondGeneration)
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation
        == secondGeneration)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .notStarted)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID == nil)

    try registry.applyManagedSSH("connected", for: replacement, helper: helper("session-second"))

    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.sessionID == "session-second")
    #expect(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation
        == secondGeneration)
  }
}
