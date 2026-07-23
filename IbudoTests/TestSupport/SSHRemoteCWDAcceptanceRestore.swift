import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

extension SSHRemoteCWDAcceptanceFixture {
  func assertProductionRestoreLaunchesFreshOpenSSH(
    plan: SessionRestorePlan,
    oldSession: SSHRemoteCWDAcceptanceSession,
    oldBinding: SSHRemoteCWDProcessBinding,
    oldSnapshot: SSHRemoteCWDSnapshot,
    oldIngress: URL
  ) async throws {
    oldSession.registry.destroy(oldSession.paneID)
    try await waitUntilEnded(paneID: oldSession.paneID, registry: oldSession.registry)
    try await waitForMissingPath(oldIngress)
    XCTAssertThrowsError(try capability.runIngressExchange(socketURL: oldIngress))

    let adapter = SSHRemoteCWDCapturingTerminalAdapter()
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: EnvironmentSessionPersistenceScheduler(),
      defaultTerminalCWD: "/local",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      sshRemoteCapabilityRuntimeFactory: {
        SSHRemoteCapabilityRuntimeCoordinator(
          bundleRootURL: self.capability.bundleRootURL,
          resolver: SSHCapabilityLaunchResolver(
            argvBuilder: SSHCapabilityArgvBuilder(
              executablePath: self.capability.sshExecutablePath)
          ),
          temporaryDirectoryURL: self.capability.temporaryDirectoryURL,
          systemConfigURL: self.capability.systemConfigURL
        )
      }
    )
    let pane = try XCTUnwrap(
      runtime.workspaceStore.workspaces.flatMap { $0.tabStore.tabs }
        .flatMap(\.paneContents).first { $0.kind == .sshTerminal })
    XCTAssertEqual(pane.sshTerminalContext?.requestedRemoteCWD?.path, "/requested/startup")
    XCTAssertNil(runtime.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: pane.id))
    let launch = try XCTUnwrap(adapter.request)
    let newBinding = try XCTUnwrap(runtime.terminalRuntimeRegistry.sshRemoteCWDBindings[pane.id])
    XCTAssertEqual(
      launch.childEnvironment[SSHRemoteCWDChannel.environmentName],
      newBinding.channel.environmentValue
    )
    XCTAssertTrue(
      launch.argv.arguments.contains("SendEnv=\(SSHRemoteCWDChannel.environmentName)"),
      launch.argv.arguments.joined(separator: " ")
    )
    XCTAssertNotEqual(newBinding.processGeneration, oldBinding.processGeneration)
    XCTAssertNotEqual(
      newBinding.channel.environmentValue,
      oldBinding.channel.environmentValue
    )
    runtime.terminalRuntimeRegistry.applySSHRemoteCWDSnapshot(
      SSHRemoteCWDStoreTransition(
        revision: UInt64.max,
        paneContentID: pane.id,
        processGeneration: oldBinding.processGeneration,
        capabilityGeneration: oldSnapshot.capabilityConnectionGeneration,
        remoteCapabilitySessionID: oldSnapshot.remoteCapabilitySessionID,
        channel: oldBinding.channel,
        launchIdentity: oldBinding.launchIdentity,
        snapshot: oldSnapshot,
        diagnostic: .accepted
      ),
      paneContentID: pane.id,
      binding: oldBinding,
      generation: oldSnapshot.capabilityConnectionGeneration
    )
    XCTAssertNil(runtime.terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: pane.id))
    try await waitForReady(paneID: pane.id, registry: runtime.terminalRuntimeRegistry)
    try await waitForIngressPublication()
    let newCapability = try XCTUnwrap(
      runtime.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id))
    XCTAssertNotEqual(newCapability.generation, oldSnapshot.capabilityConnectionGeneration)
    XCTAssertNotEqual(newCapability.sessionID, oldSnapshot.remoteCapabilitySessionID)

    let process = try SSHRemoteCWDInteractiveProcess(
      invocation: launch.argv,
      environment: launch.childEnvironment,
      outputDirectoryURL: capability.temporaryDirectoryURL
    )
    _ = try await process.waitForPattern("[$#] ")
    try process.send(
      ". \"$HOME/.ibudo/shell-integration/ibudo.bash\"; __ibudo_remote_cwd_last=''; __ibudo_remote_cwd_report\nprintf 'IBUDO_RESTORED_INITIAL channel=%s function=%s\\n' \"${#IBUDO_REMOTE_CWD_CHANNEL}\" \"$(type -t __ibudo_remote_cwd_report)\"\n"
    )
    let initialOutput = try await process.waitForMarker("IBUDO_RESTORED_INITIAL")
    XCTAssertTrue(
      initialOutput.contains(
        "IBUDO_RESTORED_INITIAL channel=0 function=function"
      ),
      initialOutput
    )
    try await waitForRemoteCWD(
      capability.remoteHomeURL.path,
      paneID: pane.id,
      registry: runtime.terminalRuntimeRegistry
    )
    let directory = capability.remoteHomeURL.appendingPathComponent("restored-cwd")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try process.send("cd \"$HOME/restored-cwd\"\nprintf 'IBUDO_RESTORED_READY\\n'\n")
    _ = try await process.waitForMarker("IBUDO_RESTORED_READY")
    try await waitForRemoteCWD(
      directory.path,
      paneID: pane.id,
      registry: runtime.terminalRuntimeRegistry
    )
    _ = try process.finish()
    runtime.terminalRuntimeRegistry.destroy(pane.id)
    try await waitUntilEnded(paneID: pane.id, registry: runtime.terminalRuntimeRegistry)
  }

  private func waitForReady(
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<2_000 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ready { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("restored capability unavailable")
  }

  private func waitForMissingPath(_ url: URL) async throws {
    for _ in 0..<500 {
      if !FileManager.default.fileExists(atPath: url.path) { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("old ingress remained after restore")
  }

  private func waitForIngressPublication() async throws {
    for _ in 0..<500 {
      if try capability.ingressPaths().count == 1 { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("restored ingress unavailable")
  }
}
