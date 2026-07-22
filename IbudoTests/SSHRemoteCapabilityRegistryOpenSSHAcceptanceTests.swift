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
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: acceptance.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(
          executablePath: acceptance.sshExecutablePath)),
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL)
    let registry = TerminalRuntimeRegistry(
      adapter: SSHRemoteCapabilityRegistryTerminalAdapter(),
      sshRemoteCapabilityRuntime: runtime)
    let paneID = PaneContentID("ssh-remote-capability-registry-lifecycle")

    let firstRequest = request(paneID: paneID, acceptance: acceptance)
    _ = registry.prepareSSHTerminal(firstRequest)
    let first = try await waitUntilReady(paneID: paneID, registry: registry)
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
      registry: registry)
    XCTAssertTrue(first.generation.isEnded)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)

    _ = registry.prepareSSHTerminal(firstRequest)
    let replacement = try await waitUntilReady(paneID: paneID, registry: registry)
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
      registry: registry)
    XCTAssertTrue(replacement.generation.isEnded)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)

    let exitPaneID = PaneContentID("ssh-remote-capability-registry-terminal-exit")
    _ = registry.prepareSSHTerminal(
      request(paneID: exitPaneID, acceptance: acceptance))
    let exited = try await waitUntilReady(paneID: exitPaneID, registry: registry)
    XCTAssertNotNil(exited.sessionID)
    let exitedProcesses = try await waitUntilLiveTransports(acceptance: acceptance)
    let exitedIngress = try XCTUnwrap(acceptance.ingressPaths().first)

    registry.processExited(exitPaneID, status: .exited(code: 0))
    try await waitUntilEnded(
      paneID: exitPaneID,
      generation: exited.generation,
      processes: exitedProcesses,
      ingress: exitedIngress,
      registry: registry)
    XCTAssertTrue(exited.generation.isEnded)
    XCTAssertNil(registry.sshRemoteCapabilitySnapshot(for: exitPaneID)?.sessionID)
  }

  private func request(
    paneID: PaneContentID,
    acceptance: SSHRemoteCapabilityAcceptanceFixture
  ) -> SSHTerminalPreparationRequest {
    SSHTerminalPreparationRequest(
      workspaceTabID: "ssh-remote-capability-registry-workspace",
      paneContentID: paneID,
      paneIndex: 0,
      launchIdentity: acceptance.manualIdentity,
      argv: SSHInvocation(
        executable: "/usr/bin/ssh", arguments: ["ssh-remote-capability-loopback"]),
      environment: acceptance.clientEnvironment)
  }

  private func waitUntilReady(
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws -> SSHRemoteCapabilitySnapshot {
    for _ in 0..<2_000 {
      if let snapshot = registry.sshRemoteCapabilitySnapshot(for: paneID),
        snapshot.state == .ready
      {
        return snapshot
      }
      if let snapshot = registry.sshRemoteCapabilitySnapshot(for: paneID),
        snapshot.state == .unavailable
      {
        throw SSHOpenSSHFixture.FixtureError.unavailable(
          "registry capability unavailable: \(String(describing: snapshot.diagnostic))")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("registry capability did not reach ready")
  }

  private func waitUntilEnded(
    paneID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    processes: [SSHRemoteCapabilityLiveTransportIdentity],
    ingress: URL,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<1_000 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.generation == generation,
        registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ended,
        processes.allSatisfy({ !processGroupExists($0.processGroupID) }),
        !FileManager.default.fileExists(atPath: ingress.path)
      {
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

@MainActor
private final class SSHRemoteCapabilityRegistryTerminalAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter, TerminalClosePreflightingAdapter, TerminalChildTerminatingAdapter
{
  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .prepared(request.paneContentID, state: .pendingSurface)
  }

  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func preflightClose(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func terminateChild(_: PaneContentID) {}
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }
}
