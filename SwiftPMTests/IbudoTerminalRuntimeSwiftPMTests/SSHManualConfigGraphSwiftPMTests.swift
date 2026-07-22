import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHManualConfigGraphSwiftPMTests")
struct SSHManualConfigGraphSwiftPMTests {
  @Test func resolverUsesSnapshotForEvaluationAndRefusesEffectiveProxy() async throws {
    let fixture = try ConfigFixture()
    let direct = try fixture.write(
      "direct.conf", "Host target\n  HostName 127.0.0.1\n  User direct-user\n")
    let resolved = try await SSHCapabilityLaunchResolver().resolve(
      paneContentID: "resolver-direct",
      generation: SSHCapabilityConnectionGeneration(),
      launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
      userConfigURL: direct,
      systemConfigURL: nil,
      capturedEnvironment: fixture.environment,
      temporaryDirectoryURL: fixture.snapshots
    )
    defer { try? resolved.cleanup() }

    #expect(resolved.effectiveConfiguration?.proxyJump == nil)
    #expect(resolved.effectiveConfiguration?.proxyCommand == nil)
    let prepared = try resolved.prepareDestination(commandKind: .probe)
    #expect(
      Array(prepared.arguments.prefix(2)) == ["-F", resolved.manualSnapshot!.rootConfigURL.path])

    let proxy = try fixture.write("proxy.conf", "Host target\n  ProxyJump bastion\n")
    await #expect(throws: SSHCapabilityLaunchResolverError.effectiveProxyUnsupported) {
      try await SSHCapabilityLaunchResolver().resolve(
        paneContentID: "resolver-proxy",
        generation: SSHCapabilityConnectionGeneration(),
        launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
        userConfigURL: proxy,
        systemConfigURL: nil,
        capturedEnvironment: fixture.environment,
        temporaryDirectoryURL: fixture.snapshots
      )
    }

    let proxyCommand = try fixture.write(
      "proxy-command.conf", "Host target\n  ProxyCommand /usr/bin/false\n")
    await #expect(throws: SSHCapabilityLaunchResolverError.effectiveProxyUnsupported) {
      try await SSHCapabilityLaunchResolver().resolve(
        paneContentID: "resolver-proxy-command",
        generation: SSHCapabilityConnectionGeneration(),
        launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
        userConfigURL: proxyCommand,
        systemConfigURL: nil,
        capturedEnvironment: fixture.environment,
        temporaryDirectoryURL: fixture.snapshots
      )
    }
  }

  @Test func localOpenSSHSnapshotMatchesLiveBeforeMutationAndDriftIsRefused() async throws {
    let fixture = try ConfigFixture()
    let include = try fixture.write(
      "included.conf", "Host target\n  HostName 127.0.0.1\n  Port 2222\n")
    let root = try fixture.write(
      "root.conf", "Include \(include.path)\nHost target\n  User tester\n")
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }

    let live = try openSSHEffectiveConfig(
      config: root, host: "target", environment: fixture.environment)
    let frozen = try openSSHEffectiveConfig(
      config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
    #expect(effectiveFields(live) == effectiveFields(frozen))

    try "Host target\n  HostName 127.0.0.2\n  Port 2200\n".write(
      to: include, atomically: true, encoding: .utf8)
    #expect(throws: SSHManualConfigGraphError.manualConfigDrift) {
      try snapshot.validateSourcesUnchanged(environment: fixture.environment)
    }
    let frozenAfterMutation = try openSSHEffectiveConfig(
      config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
    #expect(effectiveFields(frozenAfterMutation) == effectiveFields(frozen))
  }

  @Test func profileResolutionSkipsEvaluationAndUsesMinimalEnvironment() async throws {
    let fixture = try ConfigFixture()
    let profile = try SSHProfile(
      displayName: "Target",
      address: "target.example.com",
      username: "tester",
      authenticationMode: .interactive,
      createdAt: .init(timeIntervalSince1970: 0),
      updatedAt: .init(timeIntervalSince1970: 0)
    )
    let resolved = try await SSHCapabilityLaunchResolver(
      argvBuilder: SSHCapabilityArgvBuilder(executablePath: "/unavailable/ssh")
    ).resolve(
      paneContentID: "profile",
      generation: SSHCapabilityConnectionGeneration(),
      launchIdentity: SSHPaneLaunchIdentity(profile: profile),
      userConfigURL: nil,
      systemConfigURL: nil,
      capturedEnvironment: fixture.environment.merging(
        ["SECRET": "removed", "SSH_AUTH_SOCK": "/removed/agent"]) { _, new in new },
      temporaryDirectoryURL: fixture.snapshots
    )

    let prepared = try resolved.prepareDestination(commandKind: .probe)
    #expect(Array(prepared.arguments.prefix(2)) == ["-F", "/dev/null"])
    #expect(prepared.environment["SECRET"] == nil)
    #expect(prepared.environment["SSH_AUTH_SOCK"] == nil)
    #expect(prepared.environment["PATH"] == SSHCapabilityEnvironmentPolicy.systemPath)
    #expect(resolved.manualSnapshot == nil)
  }

  @Test func capturesUserBeforeSystemAndRewritesNestedIncludes() throws {
    let fixture = try ConfigFixture()
    let nested = try fixture.write(".ssh/nested.conf", "Port 2200\n")
    let user = try fixture.write(
      "user.conf", "Host target\n  Include=nested.conf\n  User user-first\n")
    let system = try fixture.write("system.conf", "Host target\n  User system-second\n")

    let snapshot = try SSHManualConfigGraphSnapshot.capture(
      userConfigURL: user,
      systemConfigURL: system,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      userSSHConfigDirectoryURL: fixture.root.appendingPathComponent(".ssh")
    )
    defer { try? snapshot.cleanup() }

    let root = try String(contentsOf: snapshot.rootConfigURL, encoding: .utf8)
    let capturedUserURL = try snapshot.capturedURL(for: user)
    let capturedSystemURL = try snapshot.capturedURL(for: system)
    #expect(
      root.range(of: capturedUserURL.path)!.lowerBound
        < root.range(of: capturedSystemURL.path)!.lowerBound)
    let capturedUser = try String(contentsOf: capturedUserURL, encoding: .utf8)
    #expect(capturedUser.contains("Host target\n  Include="))
    #expect(capturedUser.contains("  User user-first\n"))
    #expect(!capturedUser.contains("Include=nested.conf"))
    #expect(
      try String(contentsOf: snapshot.capturedURL(for: nested), encoding: .utf8) == "Port 2200\n")
  }

  @Test func expandsSupportedTokensEnvironmentTildeAndDeterministicGlobs() throws {
    let fixture = try ConfigFixture()
    _ = try fixture.write("includes/b.conf", "Port 2\n")
    _ = try fixture.write("includes/a.conf", "Port 1\n")
    let root = try fixture.write(
      "root.conf",
      "Include ${CONFIG_DIR}/*.conf ~/home.conf %d/home.conf %%-%i-%L-%l-%n-%u.conf missing/*.conf\n"
    )
    _ = try fixture.write("home.conf", "User home\n")
    _ = try fixture.write(".ssh/%-501-local-local-target-tester.conf", "User tokens\n")

    let snapshot = try SSHManualConfigGraphSnapshot.capture(
      userConfigURL: root,
      systemConfigURL: nil,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      localShortHostName: "local",
      localFullyQualifiedHostName: "local",
      localUserID: 501
    )
    defer { try? snapshot.cleanup() }

    let captured = try String(contentsOf: snapshot.capturedURL(for: root), encoding: .utf8)
    let a = fixture.root.appendingPathComponent("includes/a.conf")
    let b = fixture.root.appendingPathComponent("includes/b.conf")
    let capturedA = try snapshot.capturedURL(for: a)
    let capturedB = try snapshot.capturedURL(for: b)
    #expect(
      captured.range(of: capturedA.path)!.lowerBound
        < captured.range(of: capturedB.path)!.lowerBound)
    #expect(snapshot.sourceURLs.count == 5)
  }

  @Test(arguments: ["%C", "%h", "%j", "%k", "%p", "%r"])
  func rejectsDynamicIncludeTokens(_ token: String) throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("root.conf", "Include \(token).conf\n")
    #expect(throws: SSHManualConfigGraphError.unsupportedDynamicInclude) {
      try SSHManualConfigGraphSnapshot.capture(
        userConfigURL: root,
        systemConfigURL: nil,
        environment: fixture.environment,
        hostIntent: SSHHostIntent(rawHost: "target"),
        temporaryDirectoryURL: fixture.snapshots
      )
    }
  }

  @Test func rejectsMatchExecCyclesNonregularAndLimits() throws {
    let fixture = try ConfigFixture()
    let match = try fixture.write("match.conf", "Match host target exec \"touch forbidden\"\n")
    #expect(throws: SSHManualConfigGraphError.unsupportedMatchExec) {
      try fixture.capture(match)
    }

    let cycleA = try fixture.write(".ssh/a.conf", "Include b.conf\n")
    _ = try fixture.write(".ssh/b.conf", "Include a.conf\n")
    #expect(throws: SSHManualConfigGraphError.cycle) { try fixture.capture(cycleA) }

    let directory = fixture.root.appendingPathComponent(".ssh/directory")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let nonregular = try fixture.write("nonregular.conf", "Include directory\n")
    #expect(throws: SSHManualConfigGraphError.nonRegularSource) { try fixture.capture(nonregular) }

    let large = try fixture.write("large.conf", String(repeating: "x", count: 256 * 1024 + 1))
    #expect(throws: SSHManualConfigGraphError.sourceLimitExceeded) { try fixture.capture(large) }
  }

  @Test func optionalEqualsFormsPreserveIncludesAndRejectMatchExecWithoutSideEffects() throws {
    let fixture = try ConfigFixture()
    let included = try fixture.write("equals-included.conf", "Host target\n  Port 2200\n")
    let includeForms = [
      "Include=\(included.path)",
      "Include =\(included.path)",
      "Include= \(included.path)",
      "Include = \(included.path)",
      "iNcLuDe=\(included.path)",
    ]
    for (index, directive) in includeForms.enumerated() {
      let root = try fixture.write("equals-include-\(index).conf", "\(directive)\n")
      let snapshot = try fixture.capture(root)
      defer { try? snapshot.cleanup() }
      #expect(snapshot.sourceURLs.contains(included))
      let live = try openSSHEffectiveConfig(
        config: root, host: "target", environment: fixture.environment)
      let frozen = try openSSHEffectiveConfig(
        config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
      #expect(effectiveFields(live) == effectiveFields(frozen))
    }

    let marker = fixture.root.appendingPathComponent("match-exec-ran")
    for (index, directive) in [
      "Match=exec \"touch \(marker.path)\"",
      "Match =exec \"touch \(marker.path)\"",
      "Match= exec \"touch \(marker.path)\"",
      "Match = exec \"touch \(marker.path)\"",
      "mAtCh=!ExEc \"touch \(marker.path)\"",
    ].enumerated() {
      let root = try fixture.write("equals-match-\(index).conf", "\(directive)\n")
      #expect(throws: SSHManualConfigGraphError.unsupportedMatchExec) {
        try fixture.capture(root)
      }
      #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
  }

  @Test func dynamicMatchCriteriaAreRejectedBeforeEvaluation() throws {
    let fixture = try ConfigFixture()
    for (index, directive) in [
      "Match localnetwork 127.0.0.0/8",
      "Match=!canonical",
      "mAtCh command scp",
      "Match host target !LOCALNETWORK 10.0.0.0/8",
      "Match user tester canonical",
      "Match originalhost target command=rsync",
    ].enumerated() {
      let root = try fixture.write("dynamic-match-\(index).conf", "\(directive)\n")
      #expect(throws: SSHManualConfigGraphError.unsupportedDynamicMatch) {
        try fixture.capture(root)
      }
    }
  }

  @Test func stableMatchCriteriaRetainNativeParity() throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write(
      "stable-match.conf",
      "Host target\n  CanonicalizeHostname no\nMatch host target\n  Port 2200\n"
    )
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }
    let live = try openSSHEffectiveConfig(
      config: root, host: "target", environment: fixture.environment)
    let frozen = try openSSHEffectiveConfig(
      config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
    #expect(effectiveFields(live) == effectiveFields(frozen))
  }

  @Test func effectiveCanonicalizationIsRejected() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write(
      "canonical.conf",
      "Host target\n  CanonicalizeHostname yes\n  CanonicalDomains invalid\n"
    )
    await #expect(throws: SSHCapabilityLaunchResolverError.unsupportedDynamicMatch) {
      try await SSHCapabilityLaunchResolver().resolve(
        paneContentID: "canonical",
        generation: SSHCapabilityConnectionGeneration(),
        launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
        userConfigURL: root,
        systemConfigURL: nil,
        capturedEnvironment: fixture.environment,
        temporaryDirectoryURL: fixture.snapshots
      )
    }
  }

  @Test func rejectsAtomicReplacementDuringRead() throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("race.conf", "Host target\n")
    #expect(throws: SSHManualConfigGraphError.changingSource) {
      try SSHManualConfigGraphSnapshot.captureForTesting(
        userConfigURL: root,
        environment: fixture.environment,
        hostIntent: SSHHostIntent(rawHost: "target"),
        temporaryDirectoryURL: fixture.snapshots
      ) { url in
        try? "Host replacement\n".write(to: url, atomically: true, encoding: .utf8)
      }
    }
  }

  @Test func enforcesDepthFileCountAndTotalByteBounds() throws {
    let depthFixture = try ConfigFixture()
    for index in 0..<17 {
      let next = index == 16 ? "Host target\n" : "Include depth-\(index + 1).conf\n"
      _ = try depthFixture.write(".ssh/depth-\(index).conf", next)
    }
    #expect(throws: SSHManualConfigGraphError.graphLimitExceeded) {
      try depthFixture.capture(depthFixture.root.appendingPathComponent(".ssh/depth-0.conf"))
    }

    let countFixture = try ConfigFixture()
    for index in 0..<64 { _ = try countFixture.write(".ssh/many/\(index).conf", "# file\n") }
    let countRoot = try countFixture.write("count.conf", "Include many/*.conf\n")
    #expect(throws: SSHManualConfigGraphError.graphLimitExceeded) {
      try countFixture.capture(countRoot)
    }

    let bytesFixture = try ConfigFixture()
    let payload = "#" + String(repeating: "x", count: 255 * 1024) + "\n"
    for index in 0..<9 { _ = try bytesFixture.write(".ssh/bytes/\(index).conf", payload) }
    let bytesRoot = try bytesFixture.write("bytes.conf", "Include bytes/*.conf\n")
    #expect(throws: SSHManualConfigGraphError.graphLimitExceeded) {
      try bytesFixture.capture(bytesRoot)
    }
  }

  @Test func missingRootAndUnmatchedGlobBecomeImmutableEmptyResults() throws {
    let fixture = try ConfigFixture()
    let missing = fixture.root.appendingPathComponent("missing.conf")
    let empty = try fixture.capture(missing)
    defer { try? empty.cleanup() }
    #expect(empty.sourceURLs.isEmpty)
    #expect(try String(contentsOf: empty.rootConfigURL, encoding: .utf8).isEmpty)

    let root = try fixture.write("root.conf", "Include absent/*.conf\nHost target\n")
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }
    let captured = try String(contentsOf: snapshot.capturedURL(for: root), encoding: .utf8)
    #expect(captured.contains("unmatched-1"))
    #expect(throws: Never.self) {
      try snapshot.validateSourcesUnchanged(environment: fixture.environment)
    }
  }

  @Test func followsSymlinkAndDetectsSourceAndEnvironmentDrift() throws {
    let fixture = try ConfigFixture()
    let target = try fixture.write("target.conf", "User original\n")
    let link = fixture.root.appendingPathComponent(".ssh/linked.conf")
    try FileManager.default.createDirectory(
      at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let root = try fixture.write("root.conf", "Include linked.conf\n")
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }

    #expect(throws: Never.self) {
      try snapshot.validateSourcesUnchanged(environment: fixture.environment)
    }
    try "User changed\n".write(to: target, atomically: true, encoding: .utf8)
    #expect(throws: SSHManualConfigGraphError.manualConfigDrift) {
      try snapshot.validateSourcesUnchanged(environment: fixture.environment)
    }
    #expect(
      try String(contentsOf: snapshot.capturedURL(for: target), encoding: .utf8)
        == "User original\n")
    #expect(throws: SSHManualConfigGraphError.manualConfigDrift) {
      try snapshot.validateSourcesUnchanged(
        environment: fixture.environment.merging(["CONFIG_DIR": "/changed"]) { _, new in new })
    }
  }

  @Test func cleanupDeletesOnlyGenerationDirectory() throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("root.conf", "Host target\n")
    let snapshot = try fixture.capture(root)
    let generationDirectory = snapshot.rootConfigURL.deletingLastPathComponent()
    var directoryInfo = stat()
    var fileInfo = stat()
    #expect(lstat(generationDirectory.path, &directoryInfo) == 0)
    #expect(lstat(snapshot.rootConfigURL.path, &fileInfo) == 0)
    #expect(directoryInfo.st_mode & 0o777 == 0o700)
    #expect(fileInfo.st_mode & 0o777 == 0o600)
    try snapshot.cleanup()
    #expect(!FileManager.default.fileExists(atPath: generationDirectory.path))
    #expect(FileManager.default.fileExists(atPath: fixture.root.path))
  }

  @Test func cleanupWaitsForPreparedLeaseAndInvalidatesNewPreparation() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("root.conf", "Host target\n")
    let resolved = try await SSHCapabilityLaunchResolver().resolve(
      paneContentID: "lease",
      generation: SSHCapabilityConnectionGeneration(),
      launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
      userConfigURL: root,
      systemConfigURL: nil,
      capturedEnvironment: fixture.environment,
      temporaryDirectoryURL: fixture.snapshots
    )
    let directory = resolved.manualSnapshot!.rootConfigURL.deletingLastPathComponent()
    let prepared = try resolved.prepareDestination(commandKind: .probe)
    try resolved.cleanup()
    #expect(!FileManager.default.fileExists(atPath: directory.path))
    await #expect(throws: SSHManualConfigGraphError.snapshotUnavailable) {
      try await SSHCapabilityProcessAdapter().run(prepared)
    }
  }

  @Test func manualAuthorizationRevalidatesAtSpawnAndCannotBeReused() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("spawn-drift.conf", "Host target\n")
    let resolved = try await SSHCapabilityLaunchResolver().resolve(
      paneContentID: "spawn-drift",
      generation: SSHCapabilityConnectionGeneration(),
      launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
      userConfigURL: root,
      systemConfigURL: nil,
      capturedEnvironment: fixture.environment,
      temporaryDirectoryURL: fixture.snapshots
    )
    defer { try? resolved.cleanup() }
    let prepared = try resolved.prepareDestination(commandKind: .probe)
    try "Host changed\n".write(to: root, atomically: true, encoding: .utf8)
    await #expect(throws: SSHCapabilityLaunchResolverError.manualConfigDrift) {
      try await SSHCapabilityProcessAdapter().run(prepared)
    }
    await #expect(throws: SSHCapabilitySpawnAuthorizationError.alreadyConsumed) {
      try await SSHCapabilityProcessAdapter().run(prepared)
    }

    let profile = try SSHProfile(
      displayName: "One Shot",
      address: "target.example.com",
      authenticationMode: .interactive,
      createdAt: .init(timeIntervalSince1970: 0),
      updatedAt: .init(timeIntervalSince1970: 0)
    )
    let profileResolved = try await SSHCapabilityLaunchResolver(
      argvBuilder: SSHCapabilityArgvBuilder(executablePath: "/usr/bin/true")
    ).resolve(
      paneContentID: "one-shot-profile",
      generation: SSHCapabilityConnectionGeneration(),
      launchIdentity: SSHPaneLaunchIdentity(profile: profile),
      userConfigURL: nil,
      systemConfigURL: nil,
      capturedEnvironment: fixture.environment
    )
    let profilePrepared = try profileResolved.prepareDestination(commandKind: .probe)
    _ = try await SSHCapabilityProcessAdapter().run(profilePrepared)
    await #expect(throws: SSHCapabilitySpawnAuthorizationError.alreadyConsumed) {
      try await SSHCapabilityProcessAdapter().run(profilePrepared)
    }
  }

  @Test func generationRefusalLatchesAcrossFreshPreparations() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("latched.conf", "Host target\n")
    let validation = OneShotValidationFailure()
    let snapshot = try SSHManualConfigGraphSnapshot.captureForTesting(
      userConfigURL: root,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      sourceReadObserver: { _ in },
      validationObserver: { try validation.validate() }
    )
    defer { try? snapshot.cleanup() }
    let eligibility = SSHCapabilityGenerationEligibility()
    let generation = SSHCapabilityConnectionGeneration()
    func prepared() -> SSHCapabilityPreparedDestination {
      SSHCapabilityPreparedDestination(
        executablePath: "/usr/bin/true",
        arguments: [],
        environment: fixture.environment,
        identity: SSHCapabilityProcessIdentity(
          paneContentID: "latched",
          generation: generation,
          role: .probe
        ),
        deadline: .seconds(1),
        stdoutLimit: 64,
        stderrLimit: 64,
        authorization: SSHCapabilitySpawnAuthorization(
          snapshot: snapshot,
          environment: fixture.environment,
          eligibility: eligibility
        )
      )
    }

    validation.failNextValidation()
    await #expect(throws: SSHCapabilityLaunchResolverError.manualConfigDrift) {
      try await SSHCapabilityProcessAdapter().run(prepared())
    }
    await #expect(throws: SSHCapabilityLaunchResolverError.manualConfigDrift) {
      try await SSHCapabilityProcessAdapter().run(prepared())
    }
    #expect(validation.validationCount == 1)
  }

  @Test func cleanupFailureRemainsRetryableForCleanupAndLeaseRelease() throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("cleanup-retry.conf", "Host target\n")
    let removal = OneShotRemovalFailure()
    let snapshot = try SSHManualConfigGraphSnapshot.captureForTesting(
      userConfigURL: root,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      sourceReadObserver: { _ in },
      removalHandler: { url in try removal.remove(url) }
    )
    let directory = snapshot.rootConfigURL.deletingLastPathComponent()
    let lease = try snapshot.acquireLease()
    try snapshot.cleanup()
    lease.release()
    #expect(FileManager.default.fileExists(atPath: directory.path))
    try snapshot.cleanup()
    #expect(!FileManager.default.fileExists(atPath: directory.path))
    #expect(removal.attemptCount == 2)
  }

  @Test func userAndSystemOriginsKeepSeparateRelativeIncludeBases() throws {
    let fixture = try ConfigFixture()
    let userBase = fixture.root.appendingPathComponent("user-base")
    let systemBase = fixture.root.appendingPathComponent("system-base")
    let userIncluded = try fixture.write("user-base/shared.conf", "User user-first\n")
    let systemIncluded = try fixture.write("system-base/shared.conf", "Include nested.conf\n")
    let systemNested = try fixture.write("system-base/nested.conf", "User system-second\n")
    let userRoot = try fixture.write("user-root.conf", "Include shared.conf\n")
    let systemRoot = try fixture.write("system-root.conf", "Include shared.conf\n")
    let snapshot = try SSHManualConfigGraphSnapshot.capture(
      userConfigURL: userRoot,
      systemConfigURL: systemRoot,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      userSSHConfigDirectoryURL: userBase,
      systemSSHConfigDirectoryURL: systemBase
    )
    defer { try? snapshot.cleanup() }

    #expect(snapshot.sourceURLs.contains(userIncluded))
    #expect(snapshot.sourceURLs.contains(systemIncluded))
    #expect(snapshot.sourceURLs.contains(systemNested))
    let effective = try openSSHEffectiveConfig(
      config: snapshot.rootConfigURL, host: "target", environment: fixture.environment)
    #expect(effectiveFields(effective)["user"] == "user-first")
    let liveRoot = try fixture.write(
      "live-precedence.conf",
      "Include \(userIncluded.path)\nInclude \(systemNested.path)\n")
    let live = try openSSHEffectiveConfig(
      config: liveRoot, host: "target", environment: fixture.environment)
    #expect(effectiveFields(effective) == effectiveFields(live))
  }

  @Test func tildeExpansionUsesUserOriginOnly() throws {
    let fixture = try ConfigFixture()
    let systemBase = fixture.root.appendingPathComponent("system-base")
    let userIncluded = try fixture.write("user-tilde.conf", "User user-origin\n")
    let systemIncluded = try fixture.write(
      "system-base/~/system-tilde.conf", "Port 2200\n")
    let userHomeTrap = try fixture.write("system-tilde.conf", "Port 2299\n")
    let userRoot = try fixture.write("tilde-user-root.conf", "Include ~/user-tilde.conf\n")
    let systemRoot = try fixture.write("tilde-system-root.conf", "Include ~/system-tilde.conf\n")
    let snapshot = try SSHManualConfigGraphSnapshot.capture(
      userConfigURL: userRoot,
      systemConfigURL: systemRoot,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      userSSHConfigDirectoryURL: fixture.root.appendingPathComponent(".ssh"),
      systemSSHConfigDirectoryURL: systemBase
    )
    defer { try? snapshot.cleanup() }

    #expect(snapshot.sourceURLs.contains(userIncluded))
    #expect(snapshot.sourceURLs.contains(systemIncluded))
    #expect(!snapshot.sourceURLs.contains(userHomeTrap))
  }

  @Test func nativeGlobSupportsClassesAndSkipsLeadingDots() throws {
    let fixture = try ConfigFixture()
    for name in ["a1.conf", "a2.conf", "b1.conf", ".a3.conf"] {
      _ = try fixture.write(".ssh/glob/\(name)", "# \(name)\n")
    }
    let root = try fixture.write("root.conf", "Include glob/a[12].conf glob/*.conf\n")
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }
    let names = snapshot.sourceURLs.map(\.lastPathComponent)
    #expect(names.contains("a1.conf"))
    #expect(names.contains("a2.conf"))
    #expect(names.contains("b1.conf"))
    #expect(!names.contains(".a3.conf"))
  }

  @Test func envBoundariesAndDistinctLocalHostTokensAreExact() throws {
    let fixture = try ConfigFixture()
    _ = try fixture.write(".ssh/short.conf", "# short\n")
    _ = try fixture.write(".ssh/full.example.conf", "# full\n")
    _ = try fixture.write("one.conf", "# one\n")
    _ = try fixture.write("two.conf", "# two\n")
    _ = try fixture.write(".ssh/$PREFIX_LONG.conf", "# bare literal\n")
    let root = try fixture.write(
      "tokens.conf", "Include %L.conf %l.conf ${PREFIX}.conf $PREFIX_LONG.conf\n")
    let environment = fixture.environment.merging(
      [
        "PREFIX": fixture.root.appendingPathComponent("one").path,
        "PREFIX_LONG": fixture.root.appendingPathComponent("two").path,
      ]
    ) { _, new in new }
    let snapshot = try SSHManualConfigGraphSnapshot.capture(
      userConfigURL: root,
      systemConfigURL: nil,
      environment: environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      localShortHostName: "short",
      localFullyQualifiedHostName: "full.example",
      userSSHConfigDirectoryURL: fixture.root.appendingPathComponent(".ssh")
    )
    defer { try? snapshot.cleanup() }
    #expect(snapshot.sourceURLs.map(\.lastPathComponent).contains("short.conf"))
    #expect(snapshot.sourceURLs.map(\.lastPathComponent).contains("full.example.conf"))
    #expect(snapshot.sourceURLs.map(\.lastPathComponent).contains("one.conf"))
    #expect(snapshot.sourceURLs.map(\.lastPathComponent).contains("$PREFIX_LONG.conf"))
    #expect(!snapshot.sourceURLs.map(\.lastPathComponent).contains("two.conf"))
  }

  @Test func hardlinkCycleAndSameSizeRestoredMtimeMutationFail() throws {
    let fixture = try ConfigFixture()
    let hardlinkA = try fixture.write(".ssh/hard-a.conf", "Include hard-b.conf\n")
    let hardlinkB = fixture.root.appendingPathComponent(".ssh/hard-b.conf")
    try FileManager.default.linkItem(at: hardlinkA, to: hardlinkB)
    #expect(throws: SSHManualConfigGraphError.cycle) { try fixture.capture(hardlinkA) }

    let race = try fixture.write("ctime.conf", "Host original\n")
    let originalDate = try race.resourceValues(forKeys: [.contentModificationDateKey])
      .contentModificationDate!
    #expect(throws: SSHManualConfigGraphError.changingSource) {
      try SSHManualConfigGraphSnapshot.captureForTesting(
        userConfigURL: race,
        environment: fixture.environment,
        hostIntent: SSHHostIntent(rawHost: "target"),
        temporaryDirectoryURL: fixture.snapshots
      ) { url in
        let handle = try? FileHandle(forWritingTo: url)
        try? handle?.write(contentsOf: Data("Host replaced\n".utf8))
        try? handle?.close()
        try? FileManager.default.setAttributes(
          [.modificationDate: originalDate], ofItemAtPath: url.path)
      }
    }
  }

  @Test func conditionalIncludesAreCapturedWithoutInterpretingConditions() throws {
    let fixture = try ConfigFixture()
    let hostInclude = try fixture.write(".ssh/host.conf", "User host\n")
    let matchInclude = try fixture.write(".ssh/match.conf", "Port 2200\n")
    let root = try fixture.write(
      "conditional.conf",
      "Host target\n  Include host.conf\nMatch host other\n  Include match.conf\n")
    let snapshot = try fixture.capture(root)
    defer { try? snapshot.cleanup() }
    #expect(snapshot.sourceURLs.contains(hostInclude))
    #expect(snapshot.sourceURLs.contains(matchInclude))
    let captured = try String(contentsOf: snapshot.capturedURL(for: root), encoding: .utf8)
    #expect(captured.contains("Host target\n"))
    #expect(captured.contains("Match host other\n"))
  }

  @Test func everySupportedIncludeExpansionWorksIndividually() throws {
    let fixture = try ConfigFixture()
    let base = fixture.root.appendingPathComponent(".ssh")
    let cases: [(String, URL)] = [
      ("literal.conf", try fixture.write(".ssh/literal.conf", "# literal\n")),
      ("glob/[a].conf", try fixture.write(".ssh/glob/a.conf", "# glob\n")),
      ("${ENV_PATH}", try fixture.write("environment.conf", "# env\n")),
      ("~/home.conf", try fixture.write("home.conf", "# home\n")),
      ("%%.conf", try fixture.write(".ssh/%.conf", "# percent\n")),
      ("%d/home.conf", fixture.root.appendingPathComponent("home.conf")),
      ("%i.conf", try fixture.write(".ssh/501.conf", "# uid\n")),
      ("%L.conf", try fixture.write(".ssh/short.conf", "# short\n")),
      ("%l.conf", try fixture.write(".ssh/full.example.conf", "# full\n")),
      ("%n.conf", try fixture.write(".ssh/target.conf", "# host\n")),
      ("%u.conf", try fixture.write(".ssh/tester.conf", "# user\n")),
    ]
    for (index, entry) in cases.enumerated() {
      let root = try fixture.write("supported-\(index).conf", "Include \(entry.0)\n")
      let environment = fixture.environment.merging(
        ["ENV_PATH": fixture.root.appendingPathComponent("environment.conf").path]
      ) { _, new in new }
      let snapshot = try SSHManualConfigGraphSnapshot.capture(
        userConfigURL: root,
        systemConfigURL: nil,
        environment: environment,
        hostIntent: SSHHostIntent(rawHost: "target"),
        temporaryDirectoryURL: fixture.snapshots,
        localShortHostName: "short",
        localFullyQualifiedHostName: "full.example",
        localUserID: 501,
        userSSHConfigDirectoryURL: base
      )
      #expect(snapshot.sourceURLs.contains(entry.1.resolvingSymlinksInPath()))
      try snapshot.cleanup()
    }
  }

  @Test func currentAndKnownUserTildeExpansionAreBounded() throws {
    let fixture = try ConfigFixture()
    let current = try fixture.write("current.conf", "# current\n")
    let known = try fixture.write("known.conf", "# known\n")
    let root = try fixture.write(
      "tilde.conf", "Include ~/current.conf ~known/known.conf\n")
    let snapshot = try SSHManualConfigGraphSnapshot.captureForTesting(
      userConfigURL: root,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      sourceReadObserver: { _ in },
      accountHomeDirectories: ["known": fixture.root]
    )
    defer { try? snapshot.cleanup() }
    #expect(snapshot.sourceURLs.contains(current))
    #expect(snapshot.sourceURLs.contains(known))
  }

  @Test func snapshotObjectsAreCreatedWithOwnerOnlyModesAtomically() throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("atomic.conf", "Host target\n")
    let modes = CreationModeBox()
    let snapshot = try SSHManualConfigGraphSnapshot.captureForTesting(
      userConfigURL: root,
      environment: fixture.environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: fixture.snapshots,
      sourceReadObserver: { _ in },
      creationObserver: { url in modes.record(url) }
    )
    defer { try? snapshot.cleanup() }
    #expect(modes.directoryModes == [0o700])
    #expect(!modes.fileModes.isEmpty)
    #expect(modes.fileModes.allSatisfy { $0 == 0o600 })
  }

  @Test func streamingLeaseReleasesAtTerminalResultWhileHandleIsRetained() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("stream-lease.conf", "Host target\n")
    let snapshot = try fixture.capture(root)
    let directory = snapshot.rootConfigURL.deletingLastPathComponent()
    let prepared = SSHCapabilityPreparedDestination(
      executablePath: "/bin/sh",
      arguments: ["-c", "read line; printf done"],
      environment: fixture.environment,
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "stream-lease",
        generation: SSHCapabilityConnectionGeneration(),
        role: .primary
      ),
      deadline: .seconds(10),
      stdoutLimit: 64,
      stderrLimit: 64,
      authorization: SSHCapabilitySpawnAuthorization(
        snapshot: snapshot, environment: fixture.environment)
    )
    let process = try await SSHCapabilityProcessAdapter().startStreaming(prepared)
    #expect(process.acceptHandshake())
    try snapshot.cleanup()
    #expect(FileManager.default.fileExists(atPath: directory.path))
    await process.closeStdin()
    _ = await process.wait()
    #expect(!FileManager.default.fileExists(atPath: directory.path))
    _ = prepared
    _ = process
  }

  @Test func droppingStreamingHandleTerminatesAndReleasesSnapshotLease() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("drop-stream.conf", "Host target\n")
    let snapshot = try fixture.capture(root)
    let directory = snapshot.rootConfigURL.deletingLastPathComponent()
    let prepared = SSHCapabilityPreparedDestination(
      executablePath: "/bin/sh",
      arguments: ["-c", "trap '' TERM; sleep 5"],
      environment: fixture.environment,
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "drop-stream",
        generation: SSHCapabilityConnectionGeneration(),
        role: .primary
      ),
      deadline: .seconds(10),
      stdoutLimit: 64,
      stderrLimit: 64,
      authorization: SSHCapabilitySpawnAuthorization(
        snapshot: snapshot, environment: fixture.environment)
    )
    var process: SSHCapabilityStreamingProcess? = try await SSHCapabilityProcessAdapter(
      terminationGrace: .milliseconds(30)
    ).startStreaming(prepared)
    let weakProcess = WeakReference(process)
    let processID = process!.processID
    try snapshot.cleanup()
    process = nil

    for _ in 0..<200
    where weakProcess.value != nil || kill(-processID, 0) == 0
      || FileManager.default.fileExists(atPath: directory.path)
    {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(weakProcess.value == nil)
    #expect(kill(-processID, 0) == -1)
    #expect(!FileManager.default.fileExists(atPath: directory.path))
  }
}

private final class WeakReference<Value: AnyObject>: @unchecked Sendable {
  weak var value: Value?

  init(_ value: Value?) { self.value = value }
}

private final class CreationModeBox: @unchecked Sendable {
  private let lock = NSLock()
  private var directories: [mode_t] = []
  private var files: [mode_t] = []

  var directoryModes: [mode_t] { lock.withLock { directories } }
  var fileModes: [mode_t] { lock.withLock { files } }

  func record(_ url: URL) {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return }
    lock.withLock {
      if info.st_mode & S_IFMT == S_IFDIR {
        directories.append(info.st_mode & 0o777)
      } else {
        files.append(info.st_mode & 0o777)
      }
    }
  }
}

func openSSHEffectiveConfig(
  config: URL,
  host: String,
  environment: [String: String]
) throws -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
  process.arguments = ["-F", config.path, "-G", host]
  process.environment = environment.merging(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) { _, new in
    new
  }
  let output = Pipe()
  process.standardOutput = output
  process.standardError = Pipe()
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw SSHManualConfigGraphError.invalidSource }
  return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

func effectiveFields(_ output: String) -> [String: String] {
  let wanted = Set(["hostname", "user", "port", "proxyjump", "proxycommand"])
  return output.split(separator: "\n").reduce(into: [:]) { result, line in
    let parts = line.split(separator: " ", maxSplits: 1)
    if parts.count == 2, wanted.contains(String(parts[0])) {
      result[String(parts[0])] = String(parts[1])
    }
  }
}

final class ConfigFixture {
  let root: URL
  let snapshots: URL
  var environment: [String: String] {
    [
      "HOME": root.path, "USER": "tester", "LOGNAME": "tester",
      "CONFIG_DIR": root.appendingPathComponent("includes").path,
    ]
  }

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    snapshots = root.appendingPathComponent("snapshots")
    try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func write(_ path: String, _ contents: String) throws -> URL {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  func capture(_ rootURL: URL) throws -> SSHManualConfigGraphSnapshot {
    try SSHManualConfigGraphSnapshot.capture(
      userConfigURL: rootURL,
      systemConfigURL: nil,
      environment: environment,
      hostIntent: SSHHostIntent(rawHost: "target"),
      temporaryDirectoryURL: snapshots,
      userSSHConfigDirectoryURL: root.appendingPathComponent(".ssh")
    )
  }
}

private final class OneShotValidationFailure: @unchecked Sendable {
  private let lock = NSLock()
  private var shouldFail = false
  private var count = 0

  var validationCount: Int { lock.withLock { count } }

  func failNextValidation() { lock.withLock { shouldFail = true } }

  func validate() throws {
    try lock.withLock {
      count += 1
      if shouldFail {
        shouldFail = false
        throw SSHManualConfigGraphError.manualConfigDrift
      }
    }
  }
}

private final class OneShotRemovalFailure: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var attemptCount: Int { lock.withLock { count } }

  func remove(_ url: URL) throws {
    let attempt = lock.withLock {
      count += 1
      return count
    }
    if attempt == 1 { throw CocoaError(.fileWriteUnknown) }
    try FileManager.default.removeItem(at: url)
  }
}
