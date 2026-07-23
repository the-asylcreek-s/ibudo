import Darwin
import Foundation
import IbudoCore
import IbudoTerminalRuntime
import XCTest

@MainActor
final class SSHRemoteCapabilityOpenSSHAcceptanceTests: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE"] == "1",
      "Set IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE=1 to run isolated SSH remote-capability acceptance."
    )
  }

  func testManualAndProfileCapabilitiesReachReadyInsideDisposableFixture() async throws {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()

    let manual = try await runCapability(
      identity: acceptance.manualIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath
    )
    XCTAssertEqual(manual.snapshot.state, .ready)
    XCTAssertEqual(
      Set(manual.snapshot.summary?.capabilities ?? []),
      [.control, .filesystemTransport, .remoteToolIngress]
    )
    XCTAssertEqual(
      Set(manual.startedRoles),
      [.evaluation, .probe, .upload, .bootstrap, .primary, .filesystem, .cleanup]
    )
    XCTAssertTrue(acceptance.installedHelperExists)

    let profileProbe = try acceptance.runProfileConnectionProbe()
    XCTAssertEqual(profileProbe.status, 0, profileProbe.output)
    XCTAssertTrue(
      profileProbe.output.contains("SSH_REMOTE_CAPABILITY_PROFILE_PROBE_OK"), profileProbe.output)
    let profile = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath
    )
    XCTAssertEqual(profile.snapshot.state, .ready)
    XCTAssertEqual(
      Set(profile.startedRoles),
      [.evaluation, .probe, .primary, .filesystem, .cleanup]
    )
    XCTAssertNotEqual(manual.snapshot.generation, profile.snapshot.generation)
    XCTAssertEqual(
      Set(manual.processIdentities.map(\.role)),
      [
        .probe, .upload, .bootstrap, .primary, .filesystem, .cleanup,
      ])
    XCTAssertEqual(
      manual.processIdentities.count,
      Set(manual.processIdentities.map(\.processID)).count
    )
    XCTAssertEqual(
      manual.processIdentities.count,
      Set(manual.processIdentities.map(\.processGroupID)).count
    )
    XCTAssertEqual(
      Set(profile.processIdentities.map(\.role)),
      [
        .probe, .bootstrap, .primary, .filesystem, .cleanup,
      ])
    let capabilityArguments = acceptance.capabilityInvocationArguments
    for option in SSHCapabilityArgvBuilder.safetyOptions {
      XCTAssertTrue(capabilityArguments.contains(option), option)
    }
    XCTAssertFalse(capabilityArguments.contains("-tt"))
    if let hello = manual.primaryHello {
      XCTAssertFalse(capabilityArguments.contains(hello.sessionSecret.base64EncodedString()))
      XCTAssertFalse(capabilityArguments.contains(hello.challenge.base64EncodedString()))
    }

    let terminal = try acceptance.runIndependentTerminalCommand()
    XCTAssertEqual(terminal.status, 0)
    XCTAssertTrue(
      terminal.output.contains("IBUDO_SSH_REMOTE_CAPABILITY_TERMINAL_STILL_USABLE"))
  }

  func testUnknownTrustFailsGenericallyWithoutPromptOrAskpassAndLeavesTerminalUsable()
    async throws
  {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture(trustHost: false)

    let result = try await runCapability(
      identity: acceptance.manualIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      expectedTerminalState: .unavailable
    )
    XCTAssertEqual(result.snapshot.diagnostic, .preHandshakeUnavailable)
    XCTAssertFalse(acceptance.askpassSentinelExists)
    XCTAssertTrue(try fixture.knownHostsContents().isEmpty)

    let terminal = try acceptance.runIndependentTerminalCommand(strictHostKeyChecking: "no")
    XCTAssertEqual(terminal.status, 0)
    XCTAssertTrue(
      terminal.output.contains("IBUDO_SSH_REMOTE_CAPABILITY_TERMINAL_STILL_USABLE"))
  }

  func testLiveControlMasterIsNotReusedByCapabilityChildren() async throws {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    try acceptance.writeUserConfig(
      """
      Include config.d/connection.conf
      Host ssh-remote-capability-loopback
        ControlMaster auto
        ControlPath \(fixture.controlMasterSocketURL.path)
      """)
    let master = try acceptance.startControlMaster()
    XCTAssertTrue(try acceptance.controlMasterIsRunning(socket: master.socket))

    let result = try await runCapability(
      identity: acceptance.manualIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath)
    XCTAssertFalse(result.processIdentities.map(\.processID).contains(master.processID))
    XCTAssertTrue(try acceptance.controlMasterIsRunning(socket: master.socket))
    XCTAssertTrue(acceptance.capabilityInvocationArguments.contains("ControlPath=none"))
  }

  func testManualConfigGraphAcceptsFixedIncludesAndRefusesDynamicBehaviorBeforeExecution()
    async throws
  {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    var environment = acceptance.clientEnvironment
    environment["USER"] = NSUserName()
    let home = URL(fileURLWithPath: environment["HOME"]!)
    let ssh = home.appendingPathComponent(".ssh")
    let hostName = ProcessInfo.processInfo.hostName
    let shortHostName = String(hostName.split(separator: ".").first ?? Substring(hostName))
    let tokenFiles: [(URL, String)] = [
      (acceptance.includeDirectoryURL.appendingPathComponent("token-a.conf"), "# glob\n"),
      (home.appendingPathComponent("home-token.conf"), "# home\n"),
      (ssh.appendingPathComponent("%.conf"), "# percent\n"),
      (ssh.appendingPathComponent("\(getuid()).conf"), "# uid\n"),
      (ssh.appendingPathComponent("\(shortHostName).conf"), "# short host\n"),
      (ssh.appendingPathComponent("\(hostName).conf"), "# full host\n"),
      (ssh.appendingPathComponent("ssh-remote-capability-loopback.conf"), "# original host\n"),
      (ssh.appendingPathComponent("\(NSUserName()).conf"), "# local user\n"),
    ]
    for (url, source) in tokenFiles {
      try Data(source.utf8).write(to: url, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    environment["SSH_REMOTE_CAPABILITY_INCLUDE_FILE"] =
      acceptance.includeDirectoryURL
      .appendingPathComponent("stable.conf").path
    try acceptance.writeIncludedConfig(
      named: "stable.conf",
      source: """
        Host ssh-remote-capability-loopback
          HostName 127.0.0.1
          User \(fixture.username)
          Port \(fixture.port)
        Match host ssh-remote-capability-loopback
          ConnectTimeout 3
        """)
    try acceptance.writeUserConfig(
      """
      Include config.d/stable.conf config.d/token-[a].conf ${SSH_REMOTE_CAPABILITY_INCLUDE_FILE}
      Include ~/home-token.conf %d/home-token.conf %%.conf %i.conf %L.conf %l.conf %n.conf %u.conf
      """)

    let stable = try await resolveManual(acceptance: acceptance, environment: environment)
    XCTAssertEqual(stable.contract.effectiveConfiguration?.hostName, "127.0.0.1")
    XCTAssertEqual(stable.contract.effectiveConfiguration?.port, Int(fixture.port))
    let stableConfigURL = acceptance.includeDirectoryURL.appendingPathComponent("stable.conf")
    let expectedTokenOrder = ([stableConfigURL] + tokenFiles.map(\.0)).map {
      $0.resolvingSymlinksInPath().standardizedFileURL.path
    }
    let expectedTokenPaths = Set(expectedTokenOrder)
    let capturedTokenOrder = try XCTUnwrap(stable.contract.manualSnapshot).sourceURLs
      .map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
      .filter { expectedTokenPaths.contains($0) }
    XCTAssertEqual(capturedTokenOrder, expectedTokenOrder)
    stable.resolver.endGeneration(paneContentID: stable.paneID, generation: stable.generation)

    for token in ["%h", "%p", "%r", "%j", "%k", "%C"] {
      try acceptance.writeUserConfig("Include \(token).conf\n")
      await assertResolutionFailure(.unsupportedDynamicInclude, acceptance: acceptance)
    }

    let sentinel = fixture.rootURL.appendingPathComponent("match-exec-called")
    try acceptance.writeUserConfig("Match exec \"touch \(sentinel.path)\"\n")
    await assertResolutionFailure(.unsupportedMatchExec, acceptance: acceptance)
    XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))

    for source in [
      "Match localnetwork 127.0.0.0/8\n",
      "mAtCh !CaNoNiCaL\n",
      "Match host ssh-remote-capability-loopback command probe\n",
    ] {
      try acceptance.writeUserConfig(source)
      await assertResolutionFailure(.unsupportedDynamicMatch, acceptance: acceptance)
    }

    try acceptance.writeUserConfig(
      "Host ssh-remote-capability-loopback\n  CanonicalizeHostname yes\n")
    await assertResolutionFailure(.unsupportedDynamicMatch, acceptance: acceptance)

    try acceptance.writeUserConfig(
      "Host ssh-remote-capability-loopback\n  ProxyCommand /usr/bin/false\n")
    await assertResolutionFailure(.effectiveProxyUnsupported, acceptance: acceptance)

    try acceptance.writeUserConfig("Include config.d/stable.conf\n")
    let drift = try await resolveManual(acceptance: acceptance, environment: environment)
    let firstPrepared = try drift.contract.prepareDestination(commandKind: .probe)
    let secondPrepared = try drift.contract.prepareDestination(commandKind: .cleanup)
    let invocationsBeforeDrift = acceptance.capabilityInvocationArguments
    try acceptance.writeIncludedConfig(
      named: "stable.conf", source: "Host ssh-remote-capability-loopback\n  HostName localhost\n")
    do {
      _ = try await SSHCapabilityProcessAdapter().run(firstPrepared)
      XCTFail("config drift must refuse before spawning OpenSSH")
    } catch {
      XCTAssertEqual(error as? SSHCapabilityLaunchResolverError, .manualConfigDrift)
    }
    do {
      _ = try await SSHCapabilityProcessAdapter().run(secondPrepared)
      XCTFail("latched drift must refuse every prepared child")
    } catch {
      XCTAssertEqual(error as? SSHCapabilityLaunchResolverError, .manualConfigDrift)
    }
    XCTAssertEqual(acceptance.capabilityInvocationArguments, invocationsBeforeDrift)
    drift.resolver.endGeneration(paneContentID: drift.paneID, generation: drift.generation)

    let terminal = try acceptance.runIndependentTerminalCommand()
    XCTAssertEqual(terminal.status, 0, terminal.output)
  }

  func testIngressPermissionsFailureDegradationAndReconnectRotation() async throws {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    let firstSocket = SSHRemoteCapabilityAcceptanceBox<URL>()

    let first = try await runCapability(
      identity: acceptance.manualIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      afterReady: { _, _ in
        let permissions = try acceptance.ingressPermissions()
        XCTAssertEqual(permissions.count, 1)
        XCTAssertEqual(permissions.first?.directory, 0o700)
        XCTAssertEqual(permissions.first?.socket, 0o600)
        firstSocket.set(try XCTUnwrap(acceptance.ingressPaths().first))
      }
    )
    XCTAssertTrue(try acceptance.ingressPaths().isEmpty)

    let manualReconnectSocket = SSHRemoteCapabilityAcceptanceBox<URL>()
    let manualReconnect = try await runCapability(
      identity: acceptance.manualIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      afterReady: { _, _ in
        manualReconnectSocket.set(try XCTUnwrap(acceptance.ingressPaths().first))
      })

    let filesystemFailureSocket = SSHRemoteCapabilityAcceptanceBox<URL>()
    let degraded = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      expectedTerminalState: .degraded,
      afterReady: { store, _ in
        filesystemFailureSocket.set(try XCTUnwrap(acceptance.ingressPaths().first))
        await store.requiredTransportLost(.filesystem, diagnostic: .deadline)
      }
    )
    XCTAssertEqual(degraded.snapshot.state, SSHRemoteCapabilityState.degraded)

    let primaryFailureSocket = SSHRemoteCapabilityAcceptanceBox<URL>()
    let primaryDegraded = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      expectedTerminalState: .degraded,
      afterReady: { store, processEvidence in
        primaryFailureSocket.set(try XCTUnwrap(acceptance.ingressPaths().first))
        await processEvidence.blockWrites(for: .primary)
        let cancelled = SSHRemoteCapabilityAcceptanceBox<Bool>()
        let pending = Task {
          do {
            _ = try await store.request(
              channel: .control,
              requestID: try RemoteCapabilityRequestID("pending-before-transport-loss"),
              payload: Data(#"{"method":"control.pending"}"#.utf8),
              deadline: .seconds(30))
            cancelled.set(false)
          } catch {
            cancelled.set(true)
          }
        }
        try await processEvidence.waitUntilWriteBlocked(for: .primary)
        let loss = Task {
          await store.requiredTransportLost(.filesystem, diagnostic: .deadline)
        }
        for _ in 0..<200 where cancelled.value == nil {
          try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(cancelled.value, true)
        await processEvidence.releaseWrites(for: .primary)
        await loss.value
        await pending.value
      })
    XCTAssertEqual(primaryDegraded.snapshot.state, .degraded)

    let restoredIdentity = try JSONDecoder().decode(
      SSHPaneLaunchIdentity.self,
      from: JSONEncoder().encode(acceptance.profileIdentity))
    let restoredSocket = SSHRemoteCapabilityAcceptanceBox<URL>()
    let restored = try await runCapability(
      identity: restoredIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      afterReady: { _, _ in
        restoredSocket.set(try XCTUnwrap(acceptance.ingressPaths().first))
      })

    try acceptance.setRemoteTemporaryDirectoryMode(0o500)
    defer { try? acceptance.setRemoteTemporaryDirectoryMode(0o700) }
    let noIngress = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath
    )
    XCTAssertEqual(noIngress.snapshot.state, .ready)
    XCTAssertFalse(noIngress.snapshot.summary?.capabilities.contains(.remoteToolIngress) ?? true)

    assertTransportRotation(from: first, to: manualReconnect)
    assertTransportRotation(from: degraded, to: restored)
    XCTAssertEqual(
      Set(
        [
          firstSocket.value, manualReconnectSocket.value, filesystemFailureSocket.value,
          primaryFailureSocket.value, restoredSocket.value,
        ].compactMap { $0 }
      ).count,
      5)
    let firstProcessIDs = Set(first.processIdentities.map { $0.processID })
    let degradedProcessIDs = Set(degraded.processIdentities.map { $0.processID })
    XCTAssertTrue(firstProcessIDs.isDisjoint(with: degradedProcessIDs))
    XCTAssertTrue(
      Set(first.processIdentities.map(\.processGroupID)).isDisjoint(
        with: Set(manualReconnect.processIdentities.map(\.processGroupID))))
    let terminal = try acceptance.runIndependentTerminalCommand()
    XCTAssertEqual(terminal.status, 0, terminal.output)
  }

  func testFilesystemAndRemoteToolRequestsRouteOverExistingLiveTransports() async throws {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    let filesystemResult: SSHRemoteCapabilityAcceptanceResult
    do {
      filesystemResult = try await runCapability(
        identity: acceptance.profileIdentity,
        environment: acceptance.clientEnvironment,
        bundleRootURL: acceptance.bundleRootURL,
        temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
        systemConfigURL: acceptance.systemConfigURL,
        sshExecutablePath: acceptance.sshExecutablePath,
        afterReady: { store, processEvidence in
          let transportProcesses = Set(
            processEvidence.identities.filter { $0.role == .primary || $0.role == .filesystem }
              .map(\.processID))
          let filesystem = try await store.request(
            channel: .filesystem,
            requestID: try RemoteCapabilityRequestID("filesystem-live"),
            payload: Data(#"{"method":"filesystem.unsupported"}"#.utf8))
          XCTAssertEqual(filesystem.channel, .filesystem)
          XCTAssertEqual(filesystem.messageKind, .error)
          XCTAssertTrue(
            String(decoding: filesystem.payload, as: UTF8.self).contains("unsupported_method"))
          XCTAssertEqual(
            Set(
              processEvidence.identities.filter { $0.role == .primary || $0.role == .filesystem }
                .map(\.processID)),
            transportProcesses)
        })
    } catch {
      XCTFail("filesystem generation failed: \(error)")
      return
    }
    XCTAssertEqual(filesystemResult.snapshot.state, .ready)

    let ingressPath = SSHRemoteCapabilityAcceptanceBox<URL>()
    let ingressResult: SSHRemoteCapabilityAcceptanceResult
    do {
      ingressResult = try await runCapability(
        identity: acceptance.profileIdentity,
        environment: acceptance.clientEnvironment,
        bundleRootURL: acceptance.bundleRootURL,
        temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
        systemConfigURL: acceptance.systemConfigURL,
        sshExecutablePath: acceptance.sshExecutablePath,
        afterReady: { _, processEvidence in
          let transportProcesses = Set(
            processEvidence.identities.filter { $0.role == .primary || $0.role == .filesystem }
              .map(\.processID))
          let socket = try acceptance.ingressSocketURL(
            for: XCTUnwrap(acceptance.ingressPaths().first))
          ingressPath.set(socket)
          let request = RemoteCapabilityFrame(
            protocolVersion: 1,
            channel: .remoteTool,
            requestID: try RemoteCapabilityRequestID("remote-tool-live"),
            sequence: 0,
            messageKind: .request,
            payload: Data(#"{"method":"tool.unsupported"}"#.utf8))
          let accepted = try await Task.detached {
            try acceptance.runIngressExchange(socketURL: socket, frame: request)
          }.value
          let acceptedLines = accepted.output.split(separator: "\n")
          XCTAssertEqual(acceptedLines.count, 2, accepted.output)
          let ingressResponse = try JSONDecoder().decode(
            RemoteCapabilityFrame.self, from: Data(acceptedLines[1].utf8))
          XCTAssertEqual(ingressResponse.channel, .remoteTool)
          XCTAssertEqual(ingressResponse.messageKind, .error)
          XCTAssertTrue(
            String(decoding: ingressResponse.payload, as: UTF8.self).contains("unsupported_method"))
          let rejected = try await Task.detached {
            try acceptance.runIngressExchange(
              socketURL: socket,
              hello: #"{"protocolVersion":2,"channel":"remote_tool"}"#)
          }.value
          XCTAssertFalse(rejected.output.contains("remote_tool"), rejected.output)
          XCTAssertEqual(
            Set(
              processEvidence.identities.filter { $0.role == .primary || $0.role == .filesystem }
                .map(\.processID)),
            transportProcesses)
        })
    } catch {
      XCTFail("ingress generation failed: \(error)")
      return
    }
    XCTAssertEqual(ingressResult.snapshot.state, .ready)
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(ingressPath.value).path))
  }

  func testHandshakeIdentityFailuresNeverReachReadyAndDiagnosticsStayAllowlisted() async throws {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()

    for tamper in [
      SSHRemoteCapabilityHelloTamper.version,
      .digest,
      .hmac,
    ] {
      let result = try await runCapability(
        identity: acceptance.profileIdentity,
        environment: acceptance.clientEnvironment,
        bundleRootURL: acceptance.bundleRootURL,
        temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
        systemConfigURL: acceptance.systemConfigURL,
        sshExecutablePath: acceptance.sshExecutablePath,
        expectedTerminalState: .unavailable,
        tamperHello: tamper)
      XCTAssertEqual(result.snapshot.state, .unavailable)
      XCTAssertEqual(result.snapshot.diagnostic, .protocolMismatch)
    }

    let ready = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath)
    let allowedFields: Set<String> = [
      "operation", "role", "state", "result", "diagnostic", "durationMilliseconds",
      "protocolCategory", "helperVersionCategory", "capabilityCount",
    ]
    for event in ready.diagnostics {
      XCTAssertEqual(Set(Mirror(reflecting: event).children.compactMap(\.label)), allowedFields)
      XCTAssertTrue((event.durationMilliseconds ?? 0) <= 300_000)
      XCTAssertTrue((event.capabilityCount ?? 0) <= SSHRemoteHelperCapability.allCases.count)
    }
  }

  func testAbnormalAndUnreachableIngressCleanupIsBoundedAndNeverReusesPath() async throws {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()

    let abnormalPath = SSHRemoteCapabilityAcceptanceBox<URL>()
    _ = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      expectedTerminalState: .degraded,
      afterReady: { _, _ in
        abnormalPath.set(try XCTUnwrap(acceptance.ingressPaths().first))
        try acceptance.killInstalledHelper(transport: .primary)
      })
    let abnormal = try XCTUnwrap(abnormalPath.value)
    XCTAssertTrue(FileManager.default.fileExists(atPath: abnormal.path))

    let replacementPath = SSHRemoteCapabilityAcceptanceBox<URL>()
    _ = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      afterReady: { _, _ in
        replacementPath.set(try XCTUnwrap(acceptance.ingressPaths().first))
      })
    XCTAssertFalse(FileManager.default.fileExists(atPath: abnormal.path))
    XCTAssertNotEqual(abnormal, replacementPath.value)

    let unreachablePath = SSHRemoteCapabilityAcceptanceBox<URL>()
    _ = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      expectedTerminalState: .degraded,
      afterReady: { _, _ in
        unreachablePath.set(try XCTUnwrap(acceptance.ingressPaths().first))
        try fixture.stopDaemon()
        try acceptance.killInstalledHelper(transport: .primary)
      })
    let unreachable = try XCTUnwrap(unreachablePath.value)
    XCTAssertTrue(FileManager.default.fileExists(atPath: unreachable.path))
    try fixture.startDaemon(hostKey: .a)
    let recoveredPath = SSHRemoteCapabilityAcceptanceBox<URL>()
    _ = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      afterReady: { _, _ in
        recoveredPath.set(try XCTUnwrap(acceptance.ingressPaths().first))
      })
    XCTAssertFalse(FileManager.default.fileExists(atPath: unreachable.path))
    XCTAssertNotEqual(unreachable, recoveredPath.value)
  }

  func testFailedVerifiedCandidatePreservesInstalledHelperAndRemovesExactCandidate()
    async throws
  {
    let fixture = try makeFixture()
    fixture.enableRemoteCapabilityIsolation()
    try fixture.startDaemon(hostKey: .a)
    try fixture.writeKnownHost(.a)
    let acceptance = try fixture.makeRemoteCapabilityAcceptanceFixture()
    _ = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath)

    let cleanup = try acceptance.seedCleanupArtifacts()
    _ = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: acceptance.bundleRootURL,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath)
    XCTAssertTrue(FileManager.default.fileExists(atPath: cleanup.retained.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: cleanup.removed.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: cleanup.candidate.path))

    let usableBefore = try acceptance.runInstalledHelperSelfCheck()
    XCTAssertEqual(usableBefore.status, 0, usableBefore.output)
    let installedBytes = try Data(contentsOf: acceptance.installedHelperURL)
    let invalidBundle = try acceptance.makeInvalidSelfCheckBundle()
    let failure = try await runCapability(
      identity: acceptance.profileIdentity,
      environment: acceptance.clientEnvironment,
      bundleRootURL: invalidBundle,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL,
      systemConfigURL: acceptance.systemConfigURL,
      sshExecutablePath: acceptance.sshExecutablePath,
      expectedTerminalState: .unavailable,
      forceProbeIncompatible: true)
    XCTAssertEqual(failure.snapshot.diagnostic, .preHandshakeUnavailable)
    XCTAssertEqual(try Data(contentsOf: acceptance.installedHelperURL), installedBytes)
    XCTAssertTrue(try acceptance.uploadCandidates().isEmpty)
    let usableAfter = try acceptance.runInstalledHelperSelfCheck()
    XCTAssertEqual(usableAfter.status, 0, usableAfter.output)
    let terminal = try acceptance.runIndependentTerminalCommand()
    XCTAssertEqual(terminal.status, 0, terminal.output)
  }

  func runCapability(
    identity: SSHPaneLaunchIdentity,
    environment: [String: String],
    bundleRootURL: URL,
    temporaryDirectoryURL: URL,
    systemConfigURL: URL,
    sshExecutablePath: String,
    expectedTerminalState: SSHRemoteCapabilityState = .ready,
    tamperHello: SSHRemoteCapabilityHelloTamper? = nil,
    forceProbeIncompatible: Bool = false,
    afterReady: (
      (SSHRemoteCapabilityStore, SSHRemoteCapabilityProcessEvidence) async throws -> Void
    )? = nil
  ) async throws -> SSHRemoteCapabilityAcceptanceResult {
    let paneID = PaneContentID("ssh-remote-capability-acceptance-\(UUID().uuidString)")
    let generation = SSHCapabilityConnectionGeneration()
    let evidence = SSHRemoteCapabilityAcceptanceEvidence()
    let processEvidence = SSHRemoteCapabilityProcessEvidence()
    let resolver = SSHCapabilityLaunchResolver(
      argvBuilder: SSHCapabilityArgvBuilder(executablePath: sshExecutablePath)
    )
    evidence.record(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .evaluateConfiguration,
        role: .evaluation,
        state: .evaluating,
        result: .started
      ))
    let contract = try await resolver.resolve(
      paneContentID: paneID,
      generation: generation,
      launchIdentity: identity,
      userConfigURL: URL(fileURLWithPath: environment["HOME"]!)
        .appendingPathComponent(".ssh/config"),
      systemConfigURL: systemConfigURL,
      capturedEnvironment: environment,
      temporaryDirectoryURL: temporaryDirectoryURL
    )
    let bootstrap: SSHRemoteHelperBootstrapResult
    do {
      bootstrap = try await SSHRemoteHelperBootstrapCoordinator(
        bundleRootURL: bundleRootURL,
        executor: SSHRemoteCapabilityRecordingExecutor(
          underlying: SSHRemoteHelperAdapterExecutor(
            contract: contract,
            adapter: SSHCapabilityProcessAdapter()
          ),
          evidence: processEvidence,
          tamperHello: tamperHello,
          forceProbeIncompatible: forceProbeIncompatible
        ),
        diagnosticHandler: evidence.record
      ).start()
    } catch {
      resolver.endGeneration(paneContentID: paneID, generation: generation)
      guard expectedTerminalState == .unavailable,
        error as? SSHRemoteHelperBootstrapError == .preHandshakeUnavailable
      else {
        throw SSHOpenSSHFixture.FixtureError.unavailable(
          "\(error); diagnostics=\(evidence.diagnosticText)"
        )
      }
      let initial = SSHRemoteCapabilitySnapshot(
        paneContentID: paneID,
        generation: generation
      )
      let evaluating = try XCTUnwrap(
        SSHRemoteCapabilityReducer.reduce(
          initial,
          event: .evaluationStarted(paneContentID: paneID, generation: generation)
        ))
      let unavailable = try XCTUnwrap(
        SSHRemoteCapabilityReducer.reduce(
          evaluating,
          event: .failedBeforeReady(
            paneContentID: paneID,
            generation: generation,
            diagnostic: .preHandshakeUnavailable
          )
        ))
      return SSHRemoteCapabilityAcceptanceResult(
        snapshot: unavailable,
        startedRoles: evidence.startedRoles,
        processIdentities: processEvidence.identities,
        primaryHello: processEvidence.hello(for: .primary),
        filesystemHello: processEvidence.hello(for: .filesystem),
        diagnostics: evidence.diagnosticEvents
      )
    }
    let store = SSHRemoteCapabilityStore(
      paneContentID: paneID,
      generation: generation,
      bootstrapResult: bootstrap,
      snapshotHandler: evidence.record
    )
    let storeTask = Task { try await store.start() }
    var handledReady = false

    for _ in 0..<2_000 {
      if let snapshot = evidence.snapshot,
        snapshot.state == .ready, !handledReady
      {
        handledReady = true
        try await afterReady?(store, processEvidence)
      }
      if let snapshot = evidence.snapshot, snapshot.state == expectedTerminalState {
        if snapshot.state == .ready {
          for _ in 0..<500 {
            if evidence.startedRoles.contains(.cleanup) { break }
            try await Task.sleep(for: .milliseconds(10))
          }
        }
        await store.end()
        _ = try? await storeTask.value
        resolver.endGeneration(paneContentID: paneID, generation: generation)
        return SSHRemoteCapabilityAcceptanceResult(
          snapshot: snapshot,
          startedRoles: evidence.startedRoles,
          processIdentities: processEvidence.identities,
          primaryHello: processEvidence.hello(for: .primary),
          filesystemHello: processEvidence.hello(for: .filesystem),
          diagnostics: evidence.diagnosticEvents
        )
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    storeTask.cancel()
    await store.end()
    resolver.endGeneration(paneContentID: paneID, generation: generation)
    throw SSHOpenSSHFixture.FixtureError.unavailable(
      "SSH remote capability did not reach \(expectedTerminalState.rawValue): \(evidence.snapshotText)"
    )
  }

  func makeFixture() throws -> SSHOpenSSHFixture {
    let fixture = try SSHOpenSSHFixture.make()
    addTeardownBlock { try fixture.cleanup() }
    return fixture
  }

  func resolveManual(
    acceptance: SSHRemoteCapabilityAcceptanceFixture,
    environment: [String: String]
  ) async throws -> (
    contract: SSHCapabilityResolvedContract,
    resolver: SSHCapabilityLaunchResolver,
    paneID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let paneID = PaneContentID("ssh-remote-capability-config-\(UUID().uuidString)")
    let generation = SSHCapabilityConnectionGeneration()
    let resolver = SSHCapabilityLaunchResolver(
      argvBuilder: SSHCapabilityArgvBuilder(executablePath: acceptance.sshExecutablePath))
    let contract = try await resolver.resolve(
      paneContentID: paneID,
      generation: generation,
      launchIdentity: acceptance.manualIdentity,
      userConfigURL: acceptance.userConfigURL,
      systemConfigURL: acceptance.systemConfigURL,
      capturedEnvironment: environment,
      temporaryDirectoryURL: acceptance.temporaryDirectoryURL)
    return (contract, resolver, paneID, generation)
  }

  func assertResolutionFailure(
    _ expected: SSHCapabilityLaunchResolverError,
    acceptance: SSHRemoteCapabilityAcceptanceFixture
  ) async {
    do {
      _ = try await resolveManual(
        acceptance: acceptance, environment: acceptance.clientEnvironment)
      XCTFail("expected \(expected)")
    } catch {
      XCTAssertEqual(error as? SSHCapabilityLaunchResolverError, expected)
    }
  }

  func assertTransportRotation(
    from previous: SSHRemoteCapabilityAcceptanceResult,
    to current: SSHRemoteCapabilityAcceptanceResult
  ) {
    XCTAssertNotEqual(previous.snapshot.generation, current.snapshot.generation)
    for role in [SSHCapabilityProcessRole.primary, .filesystem] {
      let previousProcesses = previous.processIdentities.filter { $0.role == role }
      let currentProcesses = current.processIdentities.filter { $0.role == role }
      XCTAssertEqual(previousProcesses.count, 1)
      XCTAssertEqual(currentProcesses.count, 1)
      XCTAssertTrue(
        Set(previousProcesses.map(\.processID)).isDisjoint(
          with: Set(currentProcesses.map(\.processID))))
      XCTAssertTrue(
        Set(previousProcesses.map(\.processGroupID)).isDisjoint(
          with: Set(currentProcesses.map(\.processGroupID))))
      let previousHello = role == .primary ? previous.primaryHello : previous.filesystemHello
      let currentHello = role == .primary ? current.primaryHello : current.filesystemHello
      guard let previousHello, let currentHello else {
        XCTFail("missing \(role.rawValue) handshake evidence")
        continue
      }
      XCTAssertNotEqual(previousHello.sessionSecret, currentHello.sessionSecret)
      XCTAssertNotEqual(previousHello.challenge, currentHello.challenge)
    }
  }
}

struct SSHRemoteCapabilityAcceptanceResult {
  let snapshot: SSHRemoteCapabilitySnapshot
  let startedRoles: [SSHCapabilityProcessRole]
  let processIdentities: [SSHRemoteCapabilityAcceptedProcessIdentity]
  let primaryHello: RemoteCapabilityClientHello?
  let filesystemHello: RemoteCapabilityClientHello?
  let diagnostics: [SSHRemoteCapabilityDiagnosticEvent]
}

enum SSHRemoteCapabilityHelloTamper {
  case version
  case digest
  case hmac
}

private final class SSHRemoteCapabilityAcceptanceBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: Value?
  var value: Value? { lock.withLock { storage } }
  func set(_ value: Value) { lock.withLock { storage = value } }
}

private final class SSHRemoteCapabilityAcceptanceEvidence: @unchecked Sendable {
  private let lock = NSLock()
  private var snapshots: [SSHRemoteCapabilitySnapshot] = []
  private var diagnostics: [SSHRemoteCapabilityDiagnosticEvent] = []

  var snapshot: SSHRemoteCapabilitySnapshot? { lock.withLock { snapshots.last } }
  var snapshotText: String { lock.withLock { String(describing: snapshots) } }
  var diagnosticText: String { lock.withLock { String(describing: diagnostics) } }
  var diagnosticEvents: [SSHRemoteCapabilityDiagnosticEvent] { lock.withLock { diagnostics } }
  var startedRoles: [SSHCapabilityProcessRole] {
    lock.withLock {
      diagnostics.compactMap { $0.result == .started ? $0.role : nil }
    }
  }

  func record(_ snapshot: SSHRemoteCapabilitySnapshot) {
    lock.withLock { snapshots.append(snapshot) }
  }

  func record(_ diagnostic: SSHRemoteCapabilityDiagnosticEvent) {
    lock.withLock { diagnostics.append(diagnostic) }
  }
}
