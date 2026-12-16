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

  @Test func managedPaneEndYieldsOwningEndedNotificationsAndInvalidatesGeneration() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "ssh-capability-end")
    var capabilityNotifications: [SSHRemoteCapabilitySnapshot] = []
    var cwdNotifications: [SSHRemoteCWDSnapshot?] = []
    registry.bindSSHRemoteCapabilityTransitionHandler { _, snapshot in
      capabilityNotifications.append(snapshot)
    }
    registry.bindSSHRemoteCWDTransitionHandler { _, snapshot, _ in cwdNotifications.append(snapshot) }

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH(
      "connected", for: request,
      helper: """
        ,"helper":{"generation":"helper","sessionID":"session","state":"ready",
        "capabilities":["control","filesystem.transport"]}
        """)
    let generation = try #require(
      registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.generation)
    capabilityNotifications.removeAll()
    cwdNotifications.removeAll()

    registry.processExited(request.paneContentID, status: .exited(code: 0))

    #expect(generation.isEnded)
    #expect(registry.sshRemoteCapabilitySnapshot(for: request.paneContentID)?.state == .ended)
    #expect(capabilityNotifications.last?.state == .ended)
    #expect(capabilityNotifications.last?.generation == generation)
    #expect(cwdNotifications.count == 1 && cwdNotifications[0] == nil)
    #expect(registry.remoteToolDiagnostics.last?.reason == .owningEnded)
    #expect(registry.sshRemoteCapabilityGenerations[request.paneContentID] == nil)
  }

  // A shell in front that reports nothing changes only the kernel fallback; the tab store still
  // has to hear about it.
  @Test func fallbackOnlyChangesNotifyTheCWDHandler() throws {
    let registry = TerminalRuntimeRegistry(adapter: RecordingManagedSSHTerminalRuntimeAdapter())
    let request = managedSSHRequest(paneContentID: "ssh-fallback-notify")
    var fallbacks: [String?] = []
    registry.bindSSHRemoteCWDTransitionHandler { _, _, fallback in fallbacks.append(fallback?.path) }
    func helper(_ fallback: String?) -> String {
      let field = fallback.map { #","fallbackCwd":"\#($0)""# } ?? ""
      return """
        ,"helper":{"generation":"helper","sessionID":"session","state":"ready",
        "capabilities":["control","filesystem.transport"]\(field)}
        """
    }

    _ = registry.prepareManagedSSHTerminal(request)
    try registry.applyManagedSSH("connected", for: request, helper: helper(nil))
    fallbacks.removeAll()
    try registry.applyManagedSSH("connected", for: request, helper: helper("/srv/sub"))
    try registry.applyManagedSSH("connected", for: request, helper: helper("/srv/sub"))
    #expect(registry.sshTrustedRemoteCWD(for: request.paneContentID)?.path == "/srv/sub")
    try registry.applyManagedSSH("connected", for: request, helper: helper(nil))

    #expect(fallbacks == ["/srv/sub", nil])
    #expect(registry.sshTrustedRemoteCWD(for: request.paneContentID) == nil)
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
