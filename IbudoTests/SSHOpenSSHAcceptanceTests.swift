import AppKit
import Foundation
import GhosttyTerminal
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class SSHOpenSSHAcceptanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH09_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH09_ACCEPTANCE=1 to run isolated OpenSSH acceptance."
    )
  }

  func testUnknownTrustActionsUseRenderedTerminalAndOnlyOpenSSHPersistsTrust() async throws {
    let fixture = try makeFixture()
    try fixture.startDaemon(hostKey: .a)
    let fingerprint = try fixture.fingerprint(for: .a)

    let cancel = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: fixture.invocation(
        knownHosts: fixture.knownHostsURL, strictHostKeyChecking: "ask"),
      useOriginalInvocation: true,
      response: "no\n",
      waitFor: "Are you sure you want to continue connecting"
    )
    XCTAssertTrue(cancel.output.contains("[127.0.0.1]:\(fixture.port)"))
    XCTAssertTrue(cancel.output.contains("ED25519"))
    XCTAssertTrue(cancel.output.contains(fingerprint))
    XCTAssertEqual(cancel.exitDisposition, .exitStatus(255))
    XCTAssertTrue(try fixture.knownHostsContents().isEmpty)

    let once = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: fixture.invocation(knownHosts: nil, strictHostKeyChecking: "no"),
      useOriginalInvocation: true
    )
    XCTAssertTrue(once.output.contains("IBUDO_SSH09_REMOTE_COMMAND_RAN"))
    XCTAssertEqual(once.exitDisposition, .exitStatus(0))
    XCTAssertTrue(try fixture.knownHostsContents().isEmpty)

    let trusted = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: fixture.invocation(
        knownHosts: fixture.knownHostsURL, strictHostKeyChecking: "ask"),
      useOriginalInvocation: true,
      response: "yes\n",
      waitFor: "Are you sure you want to continue connecting"
    )
    let promptIndex = try XCTUnwrap(trusted.output.range(of: "Are you sure")?.lowerBound)
    let commandIndex = try XCTUnwrap(
      trusted.output.range(of: "IBUDO_SSH09_REMOTE_COMMAND_RAN")?.lowerBound)
    XCTAssertLessThan(promptIndex, commandIndex)
    XCTAssertEqual(trusted.exitDisposition, .exitStatus(0))
    XCTAssertTrue(try fixture.knownHostsContents().contains("ssh-ed25519"))
  }

  func testChangedKeyHardStopsAsUnclassifiedExited255() async throws {
    let fixture = try makeFixture()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    try fixture.stopDaemon()
    try fixture.startDaemon(hostKey: .b)

    let changed = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: fixture.invocation(
        knownHosts: fixture.knownHostsURL, strictHostKeyChecking: "ask")
    )
    XCTAssertTrue(changed.output.contains("REMOTE HOST IDENTIFICATION HAS CHANGED"))
    XCTAssertFalse(changed.output.contains("Are you sure you want to continue connecting"))
    XCTAssertEqual(changed.exitDisposition, .exitStatus(255))
    XCTAssertEqual(changed.traceExitDisposition, "exited")
  }

  func testRevokedKeyHardStopsAsUnclassifiedExited255() async throws {
    let fixture = try makeFixture()
    try fixture.startDaemon(hostKey: .b)
    try fixture.writeKnownHost(.b, revoked: true)
    let revoked = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: fixture.invocation(
        knownHosts: fixture.knownHostsURL, strictHostKeyChecking: "yes")
    )
    XCTAssertTrue(revoked.output.localizedCaseInsensitiveContains("revoked"))
    XCTAssertEqual(revoked.exitDisposition, .exitStatus(255))
    XCTAssertEqual(revoked.traceExitDisposition, "exited")
  }

  func testBatchModeSuppressionRemainsProcessBehaviorAndTraceIsPrivacyBounded() async throws {
    let fixture = try makeFixture()
    try fixture.startDaemon(hostKey: .a)
    let daemonBefore = try fixture.daemonOwnershipSnapshot()
    let knownHostsBefore = try fixture.knownHostsContents()
    let invocation = try fixture.invocation(
      knownHosts: fixture.knownHostsURL,
      strictHostKeyChecking: "ask",
      batchMode: true,
      successMarker: "IBUDO_PRIVATE_TERMINAL_BYTES"
    )
    let result = try await SSHOpenSSHTerminalHarness.run(
      fixture: fixture,
      invocation: invocation,
      response: "IBUDO_PRIVATE_TERMINAL_INPUT\n"
    )

    XCTAssertEqual(result.exitDisposition, .exitStatus(255))
    XCTAssertFalse(result.output.contains("Are you sure you want to continue connecting"))
    XCTAssertTrue(result.output.contains("Host key verification failed"))
    XCTAssertEqual(result.states, ["not_started", "launching", "running", "exited"])
    XCTAssertFalse(result.states.contains("launch_failed"))
    XCTAssertEqual(result.traceExitDisposition, "exited")
    XCTAssertEqual(result.lifecycleAttributes.last?["exit_code"] as? String, "255")
    let daemonAfter = try fixture.daemonOwnershipSnapshot()
    XCTAssertTrue(daemonBefore.processIsRunning)
    XCTAssertTrue(daemonBefore.pidFileMatchesProcess)
    XCTAssertTrue(daemonBefore.loopbackConnects)
    XCTAssertTrue(daemonAfter.processIsRunning)
    XCTAssertTrue(daemonAfter.pidFileMatchesProcess)
    XCTAssertTrue(daemonAfter.loopbackConnects)
    XCTAssertEqual(try fixture.knownHostsContents(), knownHostsBefore)
    let allowedAttributeKeys: Set<String> = [
      "diagnostic.code", "exit_code", "pane_content_id", "pane_kind", "runtime_duration_ns",
      "signal", "ssh_exit_disposition", "ssh_process_state", "terminal_state",
      "workspace_tab_id",
    ]
    for attributes in result.lifecycleAttributes {
      XCTAssertTrue(
        Set(attributes.keys).isSubset(of: allowedAttributeKeys),
        attributes.keys.sorted().joined(separator: ","))
      XCTAssertNotNil(attributes["ssh_process_state"])
      if let exitCode = attributes["exit_code"] as? String {
        XCTAssertNotNil(Int32(exitCode))
      }
      if let signal = attributes["signal"] as? String {
        XCTAssertNotNil(Int32(signal))
      }
      if let duration = attributes["runtime_duration_ns"] as? String {
        let durationNanos = try XCTUnwrap(UInt64(duration))
        XCTAssertLessThan(durationNanos, 60_000_000_000)
      }
    }
    let argv = [invocation.executable] + invocation.arguments
    var forbiddenStrings = Set(fixture.privacySensitivePaths)
    forbiddenStrings.formUnion(argv)
    forbiddenStrings.formUnion([
      "127.0.0.1", String(fixture.port), fixture.username,
      argv.joined(separator: " "), invocation.arguments.joined(separator: " "),
      "IBUDO_PRIVATE_PROFILE", "IBUDO_PRIVATE_TERMINAL_BYTES",
      "IBUDO_PRIVATE_TERMINAL_INPUT\n", result.generation,
    ])
    let violations = SSHOpenSSHTracePrivacyAuditor.violations(
      in: result.traceRecords,
      forbiddenStrings: forbiddenStrings,
      forbiddenIntegers: [
        Int64(fixture.port), Int64(result.clientPID), Int64(result.daemonPID),
      ]
    )
    XCTAssertTrue(violations.isEmpty, violations.joined(separator: ", "))
    for item in fixture.safetySnapshot(invocation: invocation) {
      XCTAssertFalse(item.contains("~/.ssh"))
      XCTAssertFalse(
        item.contains(
          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh").path))
    }
  }

  func testPlatformAndFixtureOptionsAreCurrentAndIsolated() throws {
    let fixture = try makeFixture()
    let invocation = try fixture.invocation(
      knownHosts: fixture.knownHostsURL,
      strictHostKeyChecking: "ask"
    )

    XCTAssertTrue(fixture.version.contains("OpenSSH_"))
    XCTAssertEqual(invocation.executable, "/usr/bin/ssh")
    XCTAssertTrue(invocation.arguments.starts(with: ["-F", "/dev/null", "-4", "-tt"]))
    for required in [
      "IdentitiesOnly=yes", "IdentityAgent=none", "GlobalKnownHostsFile=/dev/null",
      "CheckHostIP=no", "HashKnownHosts=no", "UpdateHostKeys=no", "VerifyHostKeyDNS=no",
      "PasswordAuthentication=no", "KbdInteractiveAuthentication=no",
      "PreferredAuthentications=publickey", "ControlMaster=no",
    ] {
      XCTAssertTrue(invocation.arguments.contains(required), required)
    }
    XCTAssertTrue(invocation.arguments.contains("127.0.0.1"))
    XCTAssertTrue(
      invocation.arguments.contains("UserKnownHostsFile=\(fixture.knownHostsURL.path)"))
    XCTAssertTrue(fixture.knownHostsURL.path.hasPrefix(fixture.rootURL.path + "/"))
  }

  func testFixtureStartsLoopbackDaemonAndCleansBoundedRoot() throws {
    let fixture = try makeFixture()
    let rootURL = fixture.rootURL
    do {
      try fixture.startDaemon(hostKey: .a)
      XCTAssertGreaterThan(fixture.daemonProcessIdentifier, 0)
      XCTAssertTrue(try fixture.fingerprint(for: .a).hasPrefix("SHA256:"))
      try fixture.stopDaemon()
      XCTAssertEqual(fixture.daemonProcessIdentifier, -1)
      try fixture.cleanup()
      XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.path))
    } catch {
      try? fixture.cleanup()
      throw error
    }
  }

  func testTimeoutCleanupStopsExactClientAndDaemonAndRemovesRoot() async throws {
    let fixture = try makeFixture()
    let rootURL = fixture.rootURL
    try fixture.startDaemon(hostKey: .a)
    let daemonPID = fixture.daemonProcessIdentifier
    let probe = SSHOpenSSHClientCleanupProbe()

    do {
      _ = try await SSHOpenSSHTerminalHarness.run(
        fixture: fixture,
        invocation: fixture.invocation(
          knownHosts: fixture.knownHostsURL,
          strictHostKeyChecking: "ask"
        ),
        waitFor: "IBUDO_SSH09_PROMPT_THAT_NEVER_APPEARS",
        promptWaitAttempts: 1,
        cleanupProbe: probe
      )
      XCTFail("expected the bounded prompt wait to fail")
    } catch {
      XCTAssertTrue(probe.clientExited)
    }

    try fixture.cleanup()
    XCTAssertEqual(kill(daemonPID, 0), -1)
    XCTAssertEqual(errno, ESRCH)
    XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.path))
  }

  func testStubbornFoundationChildEscalatesToExactSIGKILLAndReaps() async throws {
    let fixture = try makeFixture()
    let rootURL = fixture.rootURL
    let probe = SSHOpenSSHClientCleanupProbe()
    let invocation = SSHInvocation(
      executable: "/bin/sh",
      arguments: ["-c", "trap '' TERM HUP; printf IBUDO_STUBBORN_READY; while :; do :; done"]
    )

    do {
      _ = try await SSHOpenSSHTerminalHarness.run(
        fixture: fixture,
        invocation: invocation,
        useOriginalInvocation: true,
        waitFor: "IBUDO_STUBBORN_READY",
        exitWaitAttempts: 1,
        cleanupWaitAttempts: 10,
        cleanupProbe: probe
      )
      XCTFail("expected the stubborn child exit wait to fail")
    } catch {
      XCTAssertTrue(String(describing: error).contains("ssh client did not exit"))
    }

    let clientPID = try XCTUnwrap(probe.clientPID)
    XCTAssertTrue(probe.sentSignals.contains(SIGTERM))
    XCTAssertTrue(probe.sentSignals.contains(SIGKILL))
    XCTAssertTrue(probe.reaperCompleted)
    XCTAssertTrue(probe.sessionReleased)
    XCTAssertTrue(probe.retainedOwnerIsSafe)
    XCTAssertEqual(kill(clientPID, 0), -1)
    XCTAssertEqual(errno, ESRCH)
    try fixture.cleanup()
    XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.path))
  }

  func testSerializedChildOwnershipRejectsSignalAfterReapBeforeUnlock() throws {
    let reachedReapBoundary = DispatchSemaphore(value: 0)
    let releaseReapBoundary = DispatchSemaphore(value: 0)
    let signalAttemptFinished = DispatchSemaphore(value: 0)
    let tracker = SSHOpenSSHExactChildTracker(
      waitPID: { pid, status, options in
        XCTAssertEqual(options, WNOHANG)
        status.pointee = 0
        return pid
      },
      signalSender: { _, _ in
        XCTFail("signal sender must not run after child ownership was reaped")
        return 0
      },
      didRecordReapBeforeUnlock: {
        reachedReapBoundary.signal()
        releaseReapBoundary.wait()
      }
    )
    let reaperFinished = DispatchSemaphore(value: 0)
    tracker.makeReaper().reap(42_424) { _ in reaperFinished.signal() }

    XCTAssertEqual(reachedReapBoundary.wait(timeout: .now() + 1), .success)
    DispatchQueue.global(qos: .userInitiated).async {
      _ = tracker.send(signal: SIGKILL)
      signalAttemptFinished.signal()
    }
    XCTAssertEqual(signalAttemptFinished.wait(timeout: .now() + 0.05), .timedOut)

    releaseReapBoundary.signal()
    XCTAssertEqual(reaperFinished.wait(timeout: .now() + 1), .success)
    XCTAssertEqual(signalAttemptFinished.wait(timeout: .now() + 1), .success)
    XCTAssertEqual(tracker.send(signal: SIGTERM), -1)
    XCTAssertTrue(tracker.reaperCompleted)
    XCTAssertTrue(tracker.deliveredSignals.isEmpty)
  }

  func testCancellationWaitsForExactClientDaemonAndRootCleanup() async throws {
    let fixture = try makeFixture()
    try fixture.startDaemon(hostKey: .a)
    let rootURL = fixture.rootURL
    let daemonPID = fixture.daemonProcessIdentifier
    let probe = SSHOpenSSHClientCleanupProbe()
    let invocation = SSHInvocation(
      executable: "/bin/sh",
      arguments: ["-c", "trap '' TERM HUP; printf IBUDO_CANCEL_READY; while :; do :; done"]
    )

    do {
      _ = try await SSHOpenSSHTerminalHarness.run(
        fixture: fixture,
        invocation: invocation,
        useOriginalInvocation: true,
        waitFor: "IBUDO_CANCEL_READY",
        cleanupWaitAttempts: 10,
        cleanupProbe: probe,
        cancelAfterPrompt: true,
        cleanupFixtureOnFailure: true
      )
      XCTFail("expected cancellation")
    } catch is CancellationError {
    }

    XCTAssertTrue(probe.clientExited)
    XCTAssertTrue(probe.reaperCompleted)
    XCTAssertTrue(probe.managedSessionReleased)
    XCTAssertTrue(probe.terminalSessionReleased)
    XCTAssertTrue(probe.retainedOwnerIsSafe)
    XCTAssertEqual(kill(daemonPID, 0), -1)
    XCTAssertEqual(errno, ESRCH)
    XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.path))
  }

  func testDestroyedSurfaceRetainerIsFixedCapacityAndNativeOwnerOnly() throws {
    let retainer = SSHOpenSSHDestroyedSurfaceRetainer(capacity: 1)
    try retainer.retain(NSWindow())

    let snapshot = retainer.snapshot
    XCTAssertEqual(snapshot.entryCount, 1)
    XCTAssertEqual(snapshot.capacity, 1)
    XCTAssertEqual(snapshot.retainedReferenceFieldNames, ["nativeSurfaceOwner"])
    XCTAssertThrowsError(try retainer.retain(NSWindow()))
  }

  func testSensitiveFixtureSymlinksAreRejectedWithoutTouchingExternalFile() throws {
    let externalURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-ssh09-external-\(UUID().uuidString)")
    let externalContents = Data("IBUDO_EXTERNAL_MUST_NOT_CHANGE".utf8)
    try externalContents.write(to: externalURL, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: externalURL) }

    for sensitivePath in SSHOpenSSHFixture.SensitivePath.allCases {
      let fixture = try makeFixture()
      try fixture.replaceWithSymlinkForSafetyTest(sensitivePath, destination: externalURL)

      XCTAssertThrowsError(
        try fixture.exerciseSensitivePathForSafetyTest(sensitivePath)
      ) { error in
        guard case SSHOpenSSHFixture.FixtureError.unsafePath = error else {
          return XCTFail("expected unsafePath, got \(error)")
        }
      }
      XCTAssertEqual(try Data(contentsOf: externalURL), externalContents)
      try fixture.cleanup()
    }
  }

  func testOccupiedFirstPortRetriesUntilDaemonOwnsReadyPort() throws {
    let reservation = try SSHOpenSSHLoopbackPortReservation()
    let occupiedPort = reservation.port
    let fixture = try makeFixture(initialPort: occupiedPort)

    try fixture.startDaemon(hostKey: .a)
    let ownership = try fixture.daemonOwnershipSnapshot()
    XCTAssertEqual(fixture.daemonStartAttemptPorts.first, occupiedPort)
    XCTAssertGreaterThanOrEqual(fixture.daemonStartAttemptPorts.count, 2)
    XCTAssertNotEqual(fixture.port, occupiedPort)
    XCTAssertTrue(reservation.isOpen)
    XCTAssertTrue(ownership.processIsRunning)
    XCTAssertTrue(ownership.pidFileMatchesProcess)
    XCTAssertTrue(ownership.loopbackConnects)

    let daemonPID = fixture.daemonProcessIdentifier
    try fixture.cleanup()
    reservation.close()
    XCTAssertFalse(reservation.isOpen)
    XCTAssertEqual(kill(daemonPID, 0), -1)
    XCTAssertEqual(errno, ESRCH)
  }

  func testStructuredTracePrivacyCatchesTypedPIDLeaksWithoutSubstringFalsePositives() {
    let leakedPID: Int64 = 42_424
    let records: [[String: Any]] = [
      [
        "attributes": [
          "leading_whitespace": " 42424",
          "trailing_whitespace": "42424 ",
          "numeric": NSNumber(value: leakedPID),
          "unrelated": ["pid=42424", "x42424", "424240", "prefix 42424 suffix"],
        ]
      ]
    ]

    let violations = SSHOpenSSHTracePrivacyAuditor.violations(
      in: records,
      forbiddenStrings: [],
      forbiddenIntegers: [leakedPID]
    )
    XCTAssertEqual(violations.count, 3)
    XCTAssertTrue(violations.contains { $0.contains("leading_whitespace") })
    XCTAssertTrue(violations.contains { $0.contains("trailing_whitespace") })
    XCTAssertTrue(violations.contains { $0.contains("numeric") })
    XCTAssertFalse(violations.contains { $0.contains("unrelated") })
  }

  private func makeFixture() throws -> SSHOpenSSHFixture {
    try makeFixture(initialPort: nil)
  }

  private func makeFixture(initialPort: UInt16?) throws -> SSHOpenSSHFixture {
    let fixture = try SSHOpenSSHFixture.make(initialPort: initialPort)
    addTeardownBlock {
      try fixture.cleanup()
      let daemonPID = fixture.lastDaemonProcessIdentifier
      if daemonPID > 0 {
        let processLookup = kill(daemonPID, 0)
        let processLookupError = errno
        XCTAssertEqual(processLookup, -1)
        XCTAssertEqual(processLookupError, ESRCH)
      }
      XCTAssertEqual(fixture.daemonProcessIdentifier, -1)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.rootURL.path))
    }
    return fixture
  }
}
