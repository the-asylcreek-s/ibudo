import AppKit
import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoTerminalRuntime

enum SSHRemoteCWDAcceptanceShell: CaseIterable {
  case bash
  case zsh

  var executable: String {
    switch self {
    case .bash: "/bin/bash"
    case .zsh: "/bin/zsh"
    }
  }

  var startupFileName: String {
    switch self {
    case .bash: ".bash_profile"
    case .zsh: ".zshrc"
    }
  }

}

@MainActor
final class SSHRemoteCWDAcceptanceFixture {
  unowned let fixture: SSHOpenSSHFixture
  let capability: SSHRemoteCapabilityAcceptanceFixture
  let terminalSSHExecutablePath: String
  private var processes: [PaneContentID: SSHRemoteCWDInteractiveProcess] = [:]

  init(
    fixture: SSHOpenSSHFixture,
    capability: SSHRemoteCapabilityAcceptanceFixture,
    terminalSSHExecutablePath: String
  ) {
    self.fixture = fixture
    self.capability = capability
    self.terminalSSHExecutablePath = terminalSSHExecutablePath
  }

  func makeAdapter() -> SSHRemoteCWDCapturingTerminalAdapter {
    SSHRemoteCWDCapturingTerminalAdapter(executablePath: terminalSSHExecutablePath) {
      [weak self] paneID, process in
      self?.processes[paneID] = process
    }
  }

  func assertBashAndZshProjection() async throws {
    for shell in SSHRemoteCWDAcceptanceShell.allCases {
      try fixture.selectRemoteCWDShell(shell.executable)
      try await assertProjection(identity: capability.profileIdentity, shell: shell)
    }
  }

  func assertUnsupportedShellStaysUsableAndUnavailable() async throws {
    try fixture.selectRemoteCWDShell("/bin/sh")
    let adapter = makeAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)))
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let session = try await prepareSession(
      paneID: "unsupported-shell", identity: capability.profileIdentity,
      registry: registry, adapter: adapter)
    try session.process.send("printf 'IBUDO_UNSUPPORTED_SHELL_USABLE\\n'\n")
    _ = try await session.process.waitForMarker("IBUDO_UNSUPPORTED_SHELL_USABLE")
    XCTAssertNil(registry.sshRemoteCWDSnapshot(for: session.paneID))
    _ = try await session.process.finish()
    registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: registry)
  }

  func assertMissingAcceptEnvStillProjectsCWD() async throws {
    try fixture.selectRemoteCWDShell("/bin/bash")
    try await assertProjection(identity: capability.profileIdentity, shell: .bash)
  }

  func assertNineSameAccountPanesRemainIsolated() async throws {
    try writeStartupFile(for: .bash)
    var sessions: [SSHRemoteCWDAcceptanceSession] = []
    for index in 0..<9 {
      sessions.append(try await startSession(index: index))
    }
    let channels = try sessions.map {
      try XCTUnwrap($0.registry.sshRemoteCWDBindings[$0.paneID]?.channel?.environmentValue)
    }
    XCTAssertEqual(Set(channels).count, sessions.count)
    try await waitForLiveTransportCount(sessions.count * 2)

    for index in sessions.indices {
      let directory = capability.remoteHomeURL.appendingPathComponent("pane-\(index)")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let output = try await runInteractiveSSH(
        session: sessions[index],
        input: "cd \"$HOME/pane-\(index)\"\nprintf 'IBUDO_PANE_\(index)_READY\\n'\nexit\n"
      )
      XCTAssertTrue(output.contains("IBUDO_PANE_\(index)_READY"), output)
      try await waitForRemoteCWD(
        directory.path,
        paneID: sessions[index].paneID,
        registry: sessions[index].registry
      )
      for otherIndex in sessions.indices where otherIndex != index {
        let expected =
          otherIndex < index
          ? capability.remoteHomeURL.appendingPathComponent("pane-\(otherIndex)").path
          : capability.remoteHomeURL.path
        XCTAssertEqual(
          sessions[otherIndex].registry.sshRemoteCWDSnapshot(
            for: sessions[otherIndex].paneID)?.location.path,
          expected
        )
      }
    }

    let ingressPaths = try capability.ingressPaths()
    XCTAssertEqual(ingressPaths.count, sessions.count)
    for session in sessions {
      session.registry.destroy(session.paneID)
    }
    for session in sessions {
      try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
    }
    try await waitForLiveTransportCount(0)
    for directory in ingressPaths {
      XCTAssertThrowsError(
        try capability.runIngressExchange(
          socketURL: directory.appendingPathComponent("remote-tool-v1.sock"))
      ) { error in
        guard let failure = error as? SSHOpenSSHFixture.FixtureError,
          case .unavailable(let reason) = failure
        else { return XCTFail("Unexpected ingress failure: \(error)") }
        XCTAssertTrue(
          ["ingress connect failed: \(ECONNREFUSED)", "ingress connect failed: \(ENOENT)"].contains(
            reason),
          reason)
      }
    }
    for index in 9..<11 {
      if ingressPaths.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) { break }
      let recovery = try await startSession(index: index)
      let recoveryIngress = try capability.ingressPaths()
      _ = try await recovery.process.finish()
      recovery.registry.destroy(recovery.paneID)
      try await waitUntilEnded(paneID: recovery.paneID, registry: recovery.registry)
      try await waitForIngressRemoval(recoveryIngress.filter { !ingressPaths.contains($0) })
    }
    try await waitForIngressRemoval(ingressPaths)
  }

  func assertHelperDegradationKeepsInteractiveSSHUsable() async throws {
    try writeStartupFile(for: .bash)
    let session = try await startSession(index: 0)
    let process = session.process
    let directory = capability.remoteHomeURL.appendingPathComponent("degradation-cwd")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try process.send("cd \"$HOME/degradation-cwd\"\nprintf 'IBUDO_DEGRADATION_READY\\n'\n")
    _ = try await process.waitForMarker("IBUDO_DEGRADATION_READY")
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)

    try capability.killInstalledHelper(transport: .primary)
    try await waitUntilDegraded(paneID: session.paneID, registry: session.registry)
    XCTAssertNil(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    XCTAssertTrue(process.isRunning)
    try process.send("printf 'IBUDO_SAME_SESSION_STILL_USABLE\\n'\n")
    let output = try await process.waitForMarker("IBUDO_SAME_SESSION_STILL_USABLE")
    XCTAssertTrue(output.contains("IBUDO_SAME_SESSION_STILL_USABLE"), output)
    XCTAssertNil(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    _ = try await process.finish()
    session.registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
  }

  func assertHelperReplacementRetriesUnchangedCWD() async throws {
    try writeStartupFile(for: .bash)
    let delay = SSHRemoteCWDPrimaryReadDelay(delay: .zero)
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(250),
      onGroupRelinquished: {},
      signalObserver: { _, _ in },
      beforeStreamingRead: { role in
        if role == .primary { try await delay.beforeRead() }
      }
    )
    let session = try await startSession(index: 0, processAdapter: adapter)
    let process = session.process
    let directory = capability.remoteHomeURL.appendingPathComponent("replacement-cwd")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try process.send(
      "cd \"$HOME/replacement-cwd\"\nprintf 'IBUDO_REPLACEMENT_FIRST\\n'\n")
    _ = try await process.waitForMarker("IBUDO_REPLACEMENT_FIRST")
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)

    let oldCapability = try XCTUnwrap(
      session.registry.sshRemoteCapabilitySnapshot(for: session.paneID))
    let oldCWD = try XCTUnwrap(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    let oldBinding = try XCTUnwrap(session.registry.sshRemoteCWDBindings[session.paneID])
    let oldChannel = try XCTUnwrap(oldBinding.channel)
    let oldIngress = try XCTUnwrap(capability.ingressPaths().first)
    let oldPublication = try remoteCWDPublication()
    await delay.blockNextRead()
    defer { Task { await delay.release() } }
    try process.send(
      "__ibudo_remote_cwd_last=''; __ibudo_remote_cwd_report; printf 'IBUDO_OLD_FRAME_QUEUED\\n'\n")
    _ = try await process.waitForMarker("IBUDO_OLD_FRAME_QUEUED")
    try await delay.waitUntilBlocked()
    XCTAssertEqual(
      session.registry.sshRemoteCWDSnapshot(for: session.paneID)?.reportSequence,
      oldCWD.reportSequence
    )
    XCTAssertTrue(session.registry.replaceSSHRemoteCapability(for: session.paneID))
    XCTAssertNil(session.registry.sshRemoteCWDSnapshot(for: session.paneID))

    let replacement = try await waitForReplacement(
      oldGeneration: oldCapability.generation,
      paneID: session.paneID,
      registry: session.registry
    )
    XCTAssertNotEqual(replacement.generation, oldCapability.generation)
    XCTAssertNotEqual(replacement.sessionID, oldCapability.sessionID)
    let replacementPublication = try await waitForPublicationRetarget(from: oldPublication.target)
    XCTAssertEqual(replacementPublication.url, oldPublication.url)
    XCTAssertNotEqual(replacementPublication.token, oldPublication.token)
    XCTAssertNotEqual(replacementPublication.target, oldPublication.target)
    let retainedChannel = try XCTUnwrap(
      session.registry.sshRemoteCWDBindings[session.paneID]?.channel?.environmentValue)
    XCTAssertEqual(retainedChannel, oldChannel.environmentValue)
    XCTAssertEqual(
      retainedChannel.split(separator: ".").last,
      oldChannel.environmentValue.split(separator: ".").last
    )
    try await waitForIngressRemoval([oldIngress])
    XCTAssertThrowsError(
      try capability.runIngressExchange(
        socketURL: oldIngress.appendingPathComponent("remote-tool-v1.sock")))
    await delay.release()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertNil(session.registry.sshRemoteCWDSnapshot(for: session.paneID))

    session.registry.applySSHRemoteCWDSnapshot(
      SSHRemoteCWDStoreTransition(
        revision: UInt64.max - 1,
        paneContentID: session.paneID,
        processGeneration: oldBinding.processGeneration,
        capabilityGeneration: oldCapability.generation,
        remoteCapabilitySessionID: oldCapability.sessionID,
        channel: oldChannel,
        launchIdentity: oldBinding.launchIdentity,
        snapshot: oldCWD,
        diagnostic: .accepted
      ),
      paneContentID: session.paneID,
      binding: oldBinding,
      generation: oldCapability.generation
    )
    XCTAssertNil(session.registry.sshRemoteCWDSnapshot(for: session.paneID))

    try process.send("__ibudo_remote_cwd_report\nprintf 'IBUDO_REPLACEMENT_RETRY\\n'\n")
    _ = try await process.waitForMarker("IBUDO_REPLACEMENT_RETRY")
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)
    let retried = try XCTUnwrap(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    XCTAssertNotEqual(retried.reporterInstanceID, oldCWD.reporterInstanceID)
    XCTAssertEqual(retried.reportSequence, 0)
    XCTAssertEqual(retried.capabilityConnectionGeneration, replacement.generation)
    _ = try await process.finish()
    session.registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
  }

  func assertInvalidAndAdversarialReportOrdering() async throws {
    let session = try await startSession(index: 0)
    let channel = try XCTUnwrap(
      session.registry.sshRemoteCWDBindings[session.paneID]?.channel?.environmentValue)
    let process = session.process
    try process.send("__ibudo_bad_channel='\(unauthenticatedChannel(from: channel))'\n")
    let directory = capability.remoteHomeURL.appendingPathComponent("ordered-cwd")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try process.send("cd \"$HOME/ordered-cwd\"\nprintf 'IBUDO_ORDER_INITIAL\\n'\n")
    _ = try await process.waitForMarker("IBUDO_ORDER_INITIAL")
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)
    let initial = try XCTUnwrap(session.registry.sshRemoteCWDSnapshot(for: session.paneID))
    let invalidSequence = initial.reportSequence + 1
    try process.send("PROMPT_COMMAND=; printf 'IBUDO_ORDER_MANUAL_ONLY\\n'\n")
    _ = try await process.waitForMarker("IBUDO_ORDER_MANUAL_ONLY")

    try process.send(
      reporterCommand(
        channel: "$__ibudo_remote_cwd_channel",
        reporter: "$__ibudo_remote_cwd_instance",
        sequence: invalidSequence,
        path: "relative")
        + "printf 'IBUDO_ORDER_INVALID\\n'\n"
    )
    _ = try await process.waitForMarker("IBUDO_ORDER_INVALID")
    try await waitForRemoteCWDToClear(paneID: session.paneID, registry: session.registry)

    try process.send(
      reporterCommand(
        channel: "$__ibudo_remote_cwd_channel",
        reporter: "$__ibudo_remote_cwd_instance",
        sequence: invalidSequence,
        path: "$PWD")
        + "printf 'IBUDO_ORDER_STALE\\n'\n"
    )
    _ = try await process.waitForMarker("IBUDO_ORDER_STALE")
    XCTAssertNil(session.registry.sshRemoteCWDSnapshot(for: session.paneID))

    let newestSequence = invalidSequence + 1
    try process.send(
      reporterCommand(
        channel: "$__ibudo_remote_cwd_channel",
        reporter: "$__ibudo_remote_cwd_instance",
        sequence: newestSequence,
        path: "$PWD")
        + "printf 'IBUDO_ORDER_NEWEST\\n'\n"
    )
    _ = try await process.waitForMarker("IBUDO_ORDER_NEWEST")
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)

    try process.send(
      reporterCommand(
        channel: "$__ibudo_bad_channel",
        reporter: "$__ibudo_remote_cwd_instance",
        sequence: newestSequence + 1,
        path: "relative")
        + reporterCommand(
          channel: "$__ibudo_remote_cwd_channel",
          reporter: "$__ibudo_remote_cwd_instance",
          sequence: invalidSequence,
          path: "relative")
        + "printf 'IBUDO_ORDER_ADVERSARIAL\\n'\n"
    )
    _ = try await process.waitForMarker("IBUDO_ORDER_ADVERSARIAL")
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(
      session.registry.sshRemoteCWDSnapshot(for: session.paneID)?.location.path,
      directory.path
    )
    _ = try await process.finish()
    session.registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
  }

  func assertReconnectIdentityEndAndCloseRotateAuthority() async throws {
    try writeStartupFile(for: .bash)
    let paneID = PaneContentID("ssh-remote-cwd-reconnect")
    let adapter = makeAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      )
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let first = try await prepareSession(
      paneID: paneID,
      identity: capability.profileIdentity,
      registry: registry,
      adapter: adapter
    )
    _ = try await reportCWD(named: "reconnect-first", session: first)
    let firstCapability = try XCTUnwrap(registry.sshRemoteCapabilitySnapshot(for: paneID))
    let firstBinding = try XCTUnwrap(registry.sshRemoteCWDBindings[paneID])

    registry.processExited(paneID, status: .exited(code: 0))
    try await waitUntilEnded(paneID: paneID, registry: registry)
    XCTAssertNil(registry.sshRemoteCWDSnapshot(for: paneID))
    registry.destroy(paneID)

    let replacementIdentity: SSHPaneLaunchIdentity
    switch capability.profileIdentity {
    case .profile(let profileID, let revision, let snapshot):
      replacementIdentity = .profile(
        profileID: profileID,
        profileRevision: try SSHProfileRevision(revision.rawValue + 1), snapshot: snapshot)
    }
    let replacement = try await prepareSession(
      paneID: paneID,
      identity: replacementIdentity,
      registry: registry,
      adapter: adapter
    )
    let replacementCapability = try XCTUnwrap(
      registry.sshRemoteCapabilitySnapshot(for: paneID))
    let replacementBinding = try XCTUnwrap(registry.sshRemoteCWDBindings[paneID])
    let replacementChannel = try XCTUnwrap(replacementBinding.channel)
    let firstChannel = try XCTUnwrap(firstBinding.channel)
    XCTAssertNotEqual(replacement.launch.generation, first.launch.generation)
    XCTAssertNotEqual(replacementChannel.environmentValue, firstChannel.environmentValue)
    XCTAssertNotEqual(replacementCapability.generation, firstCapability.generation)
    XCTAssertNotEqual(replacementCapability.sessionID, firstCapability.sessionID)
    XCTAssertEqual(replacementBinding.launchIdentity, replacementIdentity)
    XCTAssertNotEqual(replacementBinding.launchIdentity, firstBinding.launchIdentity)
    _ = try await reportCWD(named: "reconnect-profile", session: replacement)

    XCTAssertEqual(registry.preflightUserClose(paneID, reason: .userRequested), .closed(paneID))
    XCTAssertTrue(registry.commitUserClose(paneID))
    try await waitUntilEnded(paneID: paneID, registry: registry)
    XCTAssertNil(registry.sshRemoteCWDSnapshot(for: paneID))
  }

  func assertReporterAdmissionIsIndependentOfAppProjectionLatency() async throws {
    let delay = SSHRemoteCWDPrimaryReadDelay(delay: .milliseconds(100))
    let adapter = SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(250),
      onGroupRelinquished: {},
      signalObserver: { _, _ in },
      beforeStreamingRead: { role in
        if role == .primary { try await delay.beforeRead() }
      }
    )
    let session = try await startSession(index: 0, processAdapter: adapter)
    let process = session.process
    let directory = capability.remoteHomeURL.appendingPathComponent("latency-cwd")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    await delay.blockNextRead()
    defer { Task { await delay.release() } }
    let previousCWD = session.registry.sshRemoteCWDSnapshot(for: session.paneID)
    let started = ContinuousClock.now
    let reportCommand =
      ". \"$HOME/.ibudo/shell-integration/ibudo.bash\"; "
      + "cd \"$HOME/latency-cwd\"; "
      + "__ibudo_t0=$(/usr/bin/perl -MTime::HiRes=time -e 'printf \"%.6f\", time'); "
      + "__ibudo_remote_cwd_report; "
      + "__ibudo_t1=$(/usr/bin/perl -MTime::HiRes=time -e 'printf \"%.6f\", time'); "
      + "/usr/bin/perl -e 'printf \"IBUDO_REPORT_MS=%.3f IBUDO_REPORT_DONE\\n\", "
      + "1000*($ARGV[1]-$ARGV[0])' \"$__ibudo_t0\" \"$__ibudo_t1\"\n"
    try process.send(
      reportCommand
    )
    let output = try await process.waitForPattern(#"IBUDO_REPORT_MS=[0-9]+\.[0-9]+"#)
    let admissionMilliseconds = try parseLatencyMilliseconds(output)
    XCTAssertLessThan(admissionMilliseconds, 50)
    try await delay.waitUntilBlocked()
    XCTAssertEqual(session.registry.sshRemoteCWDSnapshot(for: session.paneID), previousCWD)
    while started.duration(to: .now) <= .milliseconds(60) {
      try await Task.sleep(for: .milliseconds(5))
    }
    await delay.release()
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)
    XCTAssertGreaterThan(started.duration(to: .now), .milliseconds(50))
    let didDelay = await delay.didDelay
    XCTAssertTrue(didDelay)
    XCTAssertEqual(
      session.registry.sshRemoteCWDSnapshot(for: session.paneID)?.location.path,
      directory.path
    )
    _ = try await process.finish()
    session.registry.destroy(session.paneID)
    try await waitUntilEnded(paneID: session.paneID, registry: session.registry)
  }

  func assertActivationWaitsForIngressBeforeFirstPrompt() async throws {
    let warmup = try await startSession(index: 0)
    warmup.registry.destroy(warmup.paneID)
    try await waitUntilEnded(paneID: warmup.paneID, registry: warmup.registry)
    try writeStartupFile(for: .bash)
    try capability.delayCapabilityInvocations(milliseconds: 500)

    let paneID = PaneContentID("ssh-remote-cwd-before-ingress")
    let adapter = makeAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      )
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let invocation = try SSHArgvBuilder(executablePath: terminalSSHExecutablePath)
      .buildInvocation(for: capability.profileIdentity)
    _ = registry.prepareSSHTerminal(
      SSHTerminalPreparationRequest(
        workspaceTabID: "ssh-remote-cwd-before-ingress-workspace",
        paneContentID: paneID,
        paneIndex: 0,
        launchIdentity: capability.profileIdentity,
        argv: invocation,
        environment: capability.clientEnvironment
      ))
    let launch = try XCTUnwrap(adapter.request)
    let process = try XCTUnwrap(adapter.process, String(describing: adapter.launchError))
    try process.send("printf 'IBUDO_BEFORE_INGRESS_PROMPT\\n'\n")
    _ = try await process.waitForMarker("IBUDO_BEFORE_INGRESS_PROMPT")
    try await waitUntilReady(paneID: paneID, registry: registry)

    try process.send("printf 'IBUDO_AFTER_INGRESS_PROMPT\\n'\n")
    _ = try await process.waitForMarker("IBUDO_AFTER_INGRESS_PROMPT")
    try await waitForRemoteCWD(
      capability.remoteHomeURL.path,
      paneID: paneID,
      registry: registry
    )
    _ = try await process.finish()
    registry.destroy(paneID)
    try await waitUntilEnded(paneID: paneID, registry: registry)
  }

  func parseLatencyMilliseconds(_ output: String) throws -> Double {
    let expression = try NSRegularExpression(pattern: #"IBUDO_REPORT_MS=([0-9]+\.[0-9]+)"#)
    let range = NSRange(output.startIndex..<output.endIndex, in: output)
    guard let match = expression.firstMatch(in: output, range: range),
      let valueRange = Range(match.range(at: 1), in: output),
      let value = Double(output[valueRange])
    else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("reporter latency marker unavailable")
    }
    return value
  }

  func prepareSession(
    paneID: PaneContentID,
    identity: SSHPaneLaunchIdentity,
    registry: TerminalRuntimeRegistry,
    adapter: SSHRemoteCWDCapturingTerminalAdapter
  ) async throws -> SSHRemoteCWDAcceptanceSession {
    let invocation = try SSHArgvBuilder(executablePath: terminalSSHExecutablePath)
      .buildInvocation(for: identity)
    _ = registry.prepareSSHTerminal(
      SSHTerminalPreparationRequest(
        workspaceTabID: "ssh-remote-cwd-lifecycle-workspace",
        paneContentID: paneID,
        paneIndex: 0,
        launchIdentity: identity,
        argv: invocation,
        environment: capability.clientEnvironment
      ))
    let launch = try XCTUnwrap(adapter.request)
    try await waitUntilReady(paneID: paneID, registry: registry)
    return SSHRemoteCWDAcceptanceSession(
      paneID: paneID, registry: registry, launch: launch, process: try XCTUnwrap(adapter.process))
  }

  func reportCWD(
    named name: String,
    session: SSHRemoteCWDAcceptanceSession
  ) async throws -> String {
    let directory = capability.remoteHomeURL.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let output = try await runInteractiveSSH(
      session: session,
      input: "cd \"$HOME/\(name)\"\nprintf 'IBUDO_LIFECYCLE_READY\\n'\nexit\n"
    )
    XCTAssertTrue(output.contains("IBUDO_LIFECYCLE_READY"), output)
    try await waitForRemoteCWD(directory.path, paneID: session.paneID, registry: session.registry)
    return output
  }

  private func reporterCommand(
    channel: String,
    reporter: String,
    sequence: UInt64,
    path: String
  ) -> String {
    "printf '%s\\0%s\\0%s\\0%s\\0%s\\0' \"\(channel)\" bash \"\(reporter)\" \(sequence) \"\(path)\" | \"$__ibudo_remote_cwd_reporter\" internal-cwd-report >/dev/null 2>&1 || true\n"
  }

  private func unauthenticatedChannel(from channel: String) -> String {
    var fields = channel.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    let replacement = fields[1].first == "A" ? "B" : "A"
    fields[1].replaceSubrange(fields[1].startIndex...fields[1].startIndex, with: replacement)
    return fields.joined(separator: ".")
  }

  func startSession(
    index: Int,
    processAdapter: SSHCapabilityProcessAdapter = SSHCapabilityProcessAdapter()
  ) async throws -> SSHRemoteCWDAcceptanceSession {
    let paneID = PaneContentID("ssh-remote-cwd-concurrent-\(index)-\(UUID().uuidString)")
    let adapter = makeAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      ),
      processAdapter: processAdapter
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let invocation = try SSHArgvBuilder(executablePath: terminalSSHExecutablePath)
      .buildInvocation(for: capability.profileIdentity)
    _ = registry.prepareSSHTerminal(
      SSHTerminalPreparationRequest(
        workspaceTabID: "ssh-remote-cwd-concurrent-workspace",
        paneContentID: paneID,
        paneIndex: index,
        launchIdentity: capability.profileIdentity,
        argv: invocation,
        environment: capability.clientEnvironment
      ))
    let launch = try XCTUnwrap(adapter.request)
    try await waitUntilReady(paneID: paneID, registry: registry)
    try await waitForRemoteCWD(capability.remoteHomeURL.path, paneID: paneID, registry: registry)
    return SSHRemoteCWDAcceptanceSession(
      paneID: paneID, registry: registry, launch: launch, process: try XCTUnwrap(adapter.process))
  }

  private func waitForLiveTransportCount(_ expected: Int) async throws {
    for _ in 0..<500 {
      if try capability.liveTransportProcessIdentities().count == expected { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("live transport count did not match")
  }

  private func waitForIngressRemoval(_ paths: [URL]) async throws {
    for _ in 0..<500 {
      if paths.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable(
      "remote cwd ingress remained after cleanup: \(paths.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path))"
    )
  }

  private func waitUntilDegraded(
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<500 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .degraded { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("remote capability did not degrade")
  }

  private func waitForReplacement(
    oldGeneration: SSHCapabilityConnectionGeneration,
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws -> SSHRemoteCapabilitySnapshot {
    for _ in 0..<2_000 {
      if let snapshot = registry.sshRemoteCapabilitySnapshot(for: paneID),
        snapshot.generation != oldGeneration,
        snapshot.state == .ready
      {
        return snapshot
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("replacement capability did not become ready")
  }

  private func assertProjection(
    identity: SSHPaneLaunchIdentity,
    shell: SSHRemoteCWDAcceptanceShell
  ) async throws {
    let paneID = PaneContentID("ssh-remote-cwd-\(UUID().uuidString)")
    let adapter = makeAdapter()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: capability.bundleRootURL,
      resolver: SSHCapabilityLaunchResolver(
        argvBuilder: SSHCapabilityArgvBuilder(executablePath: capability.sshExecutablePath)
      )
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter, sshRemoteCapabilityRuntime: runtime)
    let invocation = try SSHArgvBuilder(executablePath: terminalSSHExecutablePath)
      .buildInvocation(for: identity)
    try writeStartupFile(for: shell)
    let preparation = SSHTerminalPreparationRequest(
      workspaceTabID: "ssh-remote-cwd-workspace",
      paneContentID: paneID,
      paneIndex: 0,
      launchIdentity: identity,
      argv: invocation,
      environment: capability.clientEnvironment
    )

    _ = registry.prepareSSHTerminal(preparation)
    let launch = try XCTUnwrap(adapter.request)
    let channel = try XCTUnwrap(
      registry.sshRemoteCWDBindings[paneID]?.channel?.environmentValue
    )
    XCTAssertNoThrow(try SSHRemoteCWDChannel(environmentValue: channel))
    XCTAssertFalse(launch.argv.arguments.contains(where: { $0.contains(channel) }))
    XCTAssertEqual(
      launch.argv.arguments.filter {
        $0 == "SendEnv=\(SSHRemoteCWDChannel.environmentName)"
      }.count,
      0
    )
    XCTAssertNil(launch.childEnvironment[SSHRemoteCWDChannel.environmentName])
    try await waitUntilReady(paneID: paneID, registry: registry)

    let changed = capability.remoteHomeURL.appendingPathComponent("cwd-changed")
    try FileManager.default.createDirectory(at: changed, withIntermediateDirectories: true)
    let process = try XCTUnwrap(adapter.process, String(describing: adapter.launchError))
    try await waitForRemoteCWD(capability.remoteHomeURL.path, paneID: paneID, registry: registry)
    try process.send(
      "cd \"$HOME/cwd-changed\"\nprintf 'IBUDO_CWD_CHANGED_READY\\n'\nprintf 'IBUDO_CHANNEL_STATE=%s\\n' \"${IBUDO_REMOTE_CWD_CHANNEL-unset}\"\n"
    )
    let output = try await process.waitForMarker("IBUDO_CHANNEL_STATE=unset")
    XCTAssertTrue(output.contains("IBUDO_CWD_CHANGED_READY"), output)
    XCTAssertTrue(output.contains("IBUDO_CHANNEL_STATE=unset"), output)
    XCTAssertFalse(output.contains(channel), output)
    XCTAssertFalse(output.contains(changed.path), output)
    try await waitForRemoteCWD(changed.path, paneID: paneID, registry: registry)
    XCTAssertEqual(
      registry.sshRemoteCWDSnapshot(for: paneID)?.location.trust,
      .reported
    )
    _ = try await process.finish()
    registry.destroy(paneID)
    try await waitUntilEnded(paneID: paneID, registry: registry)
  }

  private func writeStartupFile(
    for shell: SSHRemoteCWDAcceptanceShell
  ) throws {
    let source = "PS1='$ '\nstty -echo\n"
    let url = capability.remoteHomeURL.appendingPathComponent(shell.startupFileName)
    try Data(source.utf8).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  private func remoteCWDPublication() throws -> (url: URL, target: String, token: String) {
    let namespace = capability.remoteHomeURL.appendingPathComponent(".ibudo/remote-cwd-v1")
    let publications = try FileManager.default.contentsOfDirectory(
      at: namespace, includingPropertiesForKeys: nil
    ).filter {
      $0.lastPathComponent.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil
    }
    let url = try XCTUnwrap(publications.first)
    XCTAssertEqual(publications.count, 1)
    let fields = String(decoding: try Data(contentsOf: url), as: UTF8.self)
      .split(separator: "\n", omittingEmptySubsequences: false)
    XCTAssertEqual(fields.count, 4)
    return (url, String(fields[1]), String(fields[2]))
  }

  private func waitForPublicationRetarget(
    from oldTarget: String
  ) async throws -> (url: URL, target: String, token: String) {
    for _ in 0..<500 {
      let publication = try remoteCWDPublication()
      if publication.target != oldTarget { return publication }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("publication did not retarget")
  }

  func runInteractiveSSH(session: SSHRemoteCWDAcceptanceSession, input: String) async throws
    -> String
  {
    let marker = "IBUDO_COMMAND_DONE_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let commands = input.split(separator: "\n", omittingEmptySubsequences: false)
      .filter { $0 != "exit" }.joined(separator: "\n")
    try session.process.send(commands + "\nprintf '%s\\n' '" + marker + "'\n")
    return try await session.process.waitForMarker(marker)
  }

  private func waitUntilReady(
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<2_000 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ready { return }
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .unavailable {
        throw SSHOpenSSHFixture.FixtureError.unavailable("remote capability unavailable")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let last = registry.sshRemoteCapabilitySnapshot(for: paneID)
    throw SSHOpenSSHFixture.FixtureError.unavailable(
      "remote capability did not become ready (state: \(last?.state.rawValue ?? "none"), "
        + "diagnostic: \(last?.diagnostic?.rawValue ?? "none"))")
  }

  func waitForRemoteCWD(
    _ path: String,
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<500 {
      if registry.sshRemoteCWDSnapshot(for: paneID)?.location.path == path { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("remote cwd did not project")
  }

  private func waitForRemoteCWDToClear(
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<500 {
      if registry.sshRemoteCWDSnapshot(for: paneID) == nil { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("invalid current cwd did not clear")
  }

  func waitUntilEnded(
    paneID: PaneContentID,
    registry: TerminalRuntimeRegistry
  ) async throws {
    for _ in 0..<500 {
      if registry.sshRemoteCapabilitySnapshot(for: paneID)?.state == .ended {
        if let process = processes.removeValue(forKey: paneID) {
          try await process.waitForCleanup()
        }
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw SSHOpenSSHFixture.FixtureError.unavailable("remote capability did not end")
  }
}

@MainActor
struct SSHRemoteCWDAcceptanceSession {
  let paneID: PaneContentID
  let registry: TerminalRuntimeRegistry
  let launch: SSHTerminalLaunchRequest
  let process: SSHRemoteCWDInteractiveProcess
}
