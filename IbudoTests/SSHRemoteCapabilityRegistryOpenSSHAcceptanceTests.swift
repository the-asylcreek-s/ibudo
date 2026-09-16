import AppKit
import Darwin
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHRemoteCapabilityRegistryOpenSSHAcceptanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE=1 to run isolated SSH remote-capability acceptance."
    )
  }

  func testRegistryLifecycleOwnsRealCapabilityProcessesAndIngress() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    let sessions = try fixture.makeRemoteCWDAcceptanceFixture()
    let acceptance = sessions.capability
    let adapter = sessions.makeAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: acceptance.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(
          executablePath: acceptance.sshExecutablePath))
    )
    let registry = TerminalRuntimeRegistry(
      adapter: adapter,
      sshRemoteCapabilityRuntime: runtime)
    let paneID = PaneContentID("ssh-remote-capability-registry-lifecycle")
    defer { registry.destroy(paneID) }

    _ = try await sessions.prepareSession(
      paneID: paneID, identity: acceptance.profileIdentity, registry: registry, adapter: adapter)
    let first = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: paneID))
    let firstProcesses = try await waitUntilLiveTransports(acceptance: acceptance)
    let firstIngress = try XCTUnwrap(acceptance.ingressPaths().first)

    XCTAssertEqual(first.paneContentID, paneID)
    let firstSessionID = try XCTUnwrap(first.sessionID)
    XCTAssertNotNil(registry.sshProcessSnapshot(for: paneID))
    XCTAssertEqual(firstProcesses.count, 2)
    XCTAssertEqual(Set(firstProcesses.map(\.role)), [.primary, .filesystem])
    XCTAssertFalse(
      acceptance.capabilityInvocationArguments.isEmpty,
      "registry capability children must use the controlled fixture SSH executable")
    registry.destroy(paneID)
    try await waitUntilEnded(
      paneID: paneID,
      generation: first.generation,
      processes: firstProcesses,
      ingress: firstIngress,
      registry: registry, sessions: sessions, acceptance: acceptance)
    XCTAssertTrue(first.generation.isEnded)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)

    _ = try await sessions.prepareSession(
      paneID: paneID, identity: acceptance.profileIdentity, registry: registry, adapter: adapter)
    let replacement = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: paneID))
    XCTAssertFalse(FileManager.default.fileExists(atPath: firstIngress.path))
    let replacementProcesses = try await waitUntilLiveTransports(acceptance: acceptance)
    let replacementIngress = try XCTUnwrap(acceptance.ingressPaths().first)

    XCTAssertNotEqual(first.generation, replacement.generation)
    let replacementSessionID = try XCTUnwrap(replacement.sessionID)
    XCTAssertNotEqual(firstSessionID, replacementSessionID)
    XCTAssertFalse(replacement.generation.isEnded)
    XCTAssertEqual(replacementProcesses.count, 2)
    XCTAssertNotEqual(firstIngress, replacementIngress)
    XCTAssertTrue(
      Set(firstProcesses.map(\.processID)).isDisjoint(
        with: Set(replacementProcesses.map(\.processID))))
    XCTAssertTrue(
      Set(firstProcesses.map(\.processGroupID)).isDisjoint(
        with: Set(replacementProcesses.map(\.processGroupID))))
    XCTAssertEqual(
      registry.preflightUserClose(paneID, reason: .userRequested),
      .closed(paneID))
    XCTAssertTrue(registry.commitUserClose(paneID))
    try await waitUntilEnded(
      paneID: paneID,
      generation: replacement.generation,
      processes: replacementProcesses,
      ingress: replacementIngress,
      registry: registry, sessions: sessions, acceptance: acceptance)
    XCTAssertTrue(replacement.generation.isEnded)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)

    let exitPaneID = PaneContentID("ssh-remote-capability-registry-terminal-exit")
    defer { registry.destroy(exitPaneID) }
    let exitSession = try await sessions.prepareSession(
      paneID: exitPaneID, identity: acceptance.profileIdentity, registry: registry, adapter: adapter
    )
    let exited = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: exitPaneID))
    XCTAssertFalse(FileManager.default.fileExists(atPath: replacementIngress.path))
    XCTAssertNotNil(exited.sessionID)
    let exitedProcesses = try await waitUntilLiveTransports(acceptance: acceptance)
    let exitedIngress = try XCTUnwrap(acceptance.ingressPaths().first)

    _ = try await exitSession.process.finish()
    registry.processExited(exitPaneID, status: .exited(code: 0))
    try await waitUntilEnded(
      paneID: exitPaneID,
      generation: exited.generation,
      processes: exitedProcesses,
      ingress: exitedIngress,
      registry: registry, sessions: sessions, acceptance: acceptance)
    XCTAssertTrue(exited.generation.isEnded)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: exitPaneID)?.sessionID)
    if FileManager.default.fileExists(atPath: exitedIngress.path) {
      let recovery = try await sessions.startSession(index: 900)
      let recoveryIngress = try acceptance.ingressPaths()
      _ = try await recovery.process.finish()
      recovery.registry.destroy(recovery.paneID)
      try await sessions.waitUntilEnded(paneID: recovery.paneID, registry: recovery.registry)
      for directory in recoveryIngress {
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: exitedIngress.path))
  }

  private func waitUntilEnded(
    paneID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    processes: [SSHRemoteCapabilityLiveTransportIdentity],
    ingress: URL,
    registry: TerminalRuntimeRegistry,
    sessions: SSHRemoteCWDAcceptanceFixture,
    acceptance: SSHRemoteCapabilityAcceptanceFixture
  ) async throws {
    for _ in 0..<1_000 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.generation == generation,
        registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ended,
        processes.allSatisfy({ !processGroupExists($0.processGroupID) })
      {
        try await sessions.waitUntilEnded(paneID: paneID, registry: registry)
        XCTAssertThrowsError(
          try acceptance.runIngressExchange(
            socketURL: ingress.appendingPathComponent("remote-tool-v1.sock"))
        ) { error in
          guard case SSHOpenSSHFixture.FixtureError.unavailable(let message) = error else {
            return XCTFail("Expected unreachable retired ingress, got \(error)")
          }
          XCTAssertTrue(
            [ENOENT, ECONNREFUSED].contains { message == "ingress connect failed: \($0)" }, message)
        }
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("registry capability did not end cleanly")
  }

  private func waitUntilLiveTransports(
    acceptance: SSHRemoteCapabilityAcceptanceFixture
  ) async throws -> [SSHRemoteCapabilityLiveTransportIdentity] {
    for _ in 0..<500 {
      let processes = try acceptance.liveTransportProcessIdentities()
      if Set(processes.map(\.role)) == [.primary, .filesystem] { return processes }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("live transports were not observable")
  }

  private func processGroupExists(_ processGroupID: pid_t) -> Bool {
    errno = 0
    return kill(-processGroupID, 0) == 0 || errno == EPERM
  }
}
