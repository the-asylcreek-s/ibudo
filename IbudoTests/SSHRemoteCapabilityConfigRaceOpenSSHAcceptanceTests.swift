import Darwin
import Foundation
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class SSHRemoteCapabilityConfigRaceOpenSSHAcceptanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE=1 to run isolated SSH remote-capability acceptance."
    )
  }

  func testMutationAfterAuthorizationCheckCannotRetargetChild() async throws {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    try acceptance.writeUserConfig(
      "Include config.d/stable.conf config.d/connection.conf\n")
    try acceptance.writeIncludedConfig(
      named: "stable.conf",
      source: """
        Host ssh-remote-capability-loopback
          HostName 127.0.0.1
          User \(fixture.username)
          Port \(fixture.port)
        """)
    let paneID = PaneContentID("ssh-remote-capability-post-check-race")
    let generation = SSHCapabilityConnectionGeneration()
    let resolver = SSHCapabilityLaunchResolver(
      argvBuilder: SSHCapabilityArgvBuilder(executablePath: acceptance.sshExecutablePath))
    let contract = try await resolver.resolve(
      paneContentID: paneID,
      generation: generation,
      launchIdentity: acceptance.manualIdentity,
      userConfigURL: acceptance.userConfigURL,
      systemConfigURL: acceptance.systemConfigURL,
      capturedEnvironment: acceptance.clientEnvironment,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL)
    defer { resolver.endGeneration(paneContentID: paneID, generation: generation) }
    let spawnBarrier = SSHCapabilityPostAuthorizationSpawnBarrier()
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(250),
      onGroupRelinquished: {},
      signalObserver: { _, _ in },
      onDescriptorCreationBoundary: spawnBarrier.pauseBeforeFirstSpawn)
    let prepared = try contract.prepareDestination(commandKind: .probe)
      .appendingRemoteCommand(
        SSHRemoteHelperShellCommand(
          script: "printf SSH_REMOTE_CAPABILITY_POST_CHECK_IMMUTABLE",
          arguments: []))

    let existingFIFOs = descriptorFIFOPaths()
    let execution = Task.detached { try await adapter.run(prepared) }
    guard spawnBarrier.waitUntilPaused() else {
      spawnBarrier.resume()
      execution.cancel()
      return XCTFail("descriptor creation did not reach the controlled boundary")
    }
    defer { spawnBarrier.resume() }
    try acceptance.writeIncludedConfig(
      named: "stable.conf",
      source: "Host ssh-remote-capability-loopback\n  HostName 127.0.0.2\n  Port 1\n")
    spawnBarrier.resume()
    let output = try await execution.value

    XCTAssertEqual(output.exitCode, 0, String(decoding: output.stderr, as: UTF8.self))
    XCTAssertEqual(
      String(decoding: output.stdout, as: UTF8.self), "SSH_REMOTE_CAPABILITY_POST_CHECK_IMMUTABLE")
    XCTAssertTrue(spawnBarrier.waitUntilWorkerExited())
    XCTAssertEqual(descriptorFIFOPaths(), existingFIFOs)
  }

  func testControlledFixtureWaitsTimeOutAndReapOwnedProcess() async throws {
    let evidence = SSHRemoteCapabilityProcessEvidence()
    await evidence.blockWrites(for: .primary)
    do {
      try await evidence.waitUntilWriteBlocked(for: .primary, timeout: .milliseconds(50))
      XCTFail("expected the blocked-write wait to time out")
    } catch {
      XCTAssertFalse(error is CancellationError)
    }
    let blockedAfterTimeout = await evidence.writeIsBlocked(for: .primary)
    XCTAssertFalse(blockedAfterTimeout)

    await evidence.blockWrites(for: .primary)
    let cancelledWait = Task {
      try await evidence.waitUntilWriteBlocked(for: .primary, timeout: .seconds(5))
    }
    cancelledWait.cancel()
    do {
      try await cancelledWait.value
      XCTFail("expected cancellation")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    let blockedAfterCancellation = await evidence.writeIsBlocked(for: .primary)
    XCTAssertFalse(blockedAfterCancellation)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["30"]
    try process.run()
    let processID = process.processIdentifier

    XCTAssertThrowsError(
      try SSHRemoteCapabilityAcceptanceFixture.waitForFixtureProcess(
        process,
        timeout: 0.05,
        command: "/bin/sleep 30"
      ))
    XCTAssertFalse(process.isRunning)
    var status: Int32 = 0
    XCTAssertEqual(waitpid(processID, &status, WNOHANG), -1)
    XCTAssertEqual(errno, ECHILD)
  }

  private func descriptorFIFOPaths() -> Set<String> {
    let directory = FileManager.default.temporaryDirectory
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil
      )) ?? []
    return Set(entries.filter { $0.lastPathComponent.hasPrefix(".ibudo-ssh-pipe-") }.map(\.path))
  }
}

private final class SSHCapabilityPostAuthorizationSpawnBarrier: @unchecked Sendable {
  private let lock = NSLock()
  private let paused = DispatchSemaphore(value: 0)
  private let resumeSignal = DispatchSemaphore(value: 0)
  private let workerExited = DispatchSemaphore(value: 0)
  private var didPause = false
  private var didResume = false

  func pauseBeforeFirstSpawn() {
    let shouldPause = lock.withLock {
      guard !didPause else { return false }
      didPause = true
      return true
    }
    guard shouldPause else { return }
    defer { workerExited.signal() }
    paused.signal()
    resumeSignal.wait()
  }

  func waitUntilPaused() -> Bool {
    paused.wait(timeout: .now() + 5) == .success
  }

  func resume() {
    let shouldResume = lock.withLock {
      guard !didResume else { return false }
      didResume = true
      return true
    }
    if shouldResume { resumeSignal.signal() }
  }

  func waitUntilWorkerExited() -> Bool {
    workerExited.wait(timeout: .now() + 5) == .success
  }
}
