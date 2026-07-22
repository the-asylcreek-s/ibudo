import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSH capability generation eligibility")
struct SSHCapabilityGenerationEligibilitySwiftPMTests {
  @Test func dynamicMatchRefusalSurvivesSourceRepairForSameGeneration() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("dynamic-latch.conf", "Match localnetwork 127.0.0.0/8\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()

    await #expect(throws: SSHCapabilityLaunchResolverError.unsupportedDynamicMatch) {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }
    try "Host target\n  HostName 127.0.0.1\n".write(
      to: root, atomically: true, encoding: .utf8)
    await #expect(throws: SSHCapabilityLaunchResolverError.unsupportedDynamicMatch) {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }

    let fresh = try await resolve(
      resolver,
      generation: SSHCapabilityConnectionGeneration(),
      root: root,
      fixture: fixture
    )
    try fresh.cleanup()
  }

  @Test func proxyRefusalSurvivesSourceRepairForSameGeneration() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("proxy-latch.conf", "Host target\n  ProxyJump bastion\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()

    await #expect(throws: SSHCapabilityLaunchResolverError.effectiveProxyUnsupported) {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }
    try "Host target\n  HostName 127.0.0.1\n".write(
      to: root, atomically: true, encoding: .utf8)
    await #expect(throws: SSHCapabilityLaunchResolverError.effectiveProxyUnsupported) {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }

    let fresh = try await resolve(
      resolver,
      generation: SSHCapabilityConnectionGeneration(),
      root: root,
      fixture: fixture
    )
    try fresh.cleanup()
  }

  @Test func spawnDriftRefusalSurvivesRepairAndRepeatedResolution() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("spawn-latch.conf", "Host target\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation, root: root, fixture: fixture)
    defer { try? resolved.cleanup() }
    let prepared = try resolved.prepareDestination(commandKind: .probe)

    try "Host changed\n".write(to: root, atomically: true, encoding: .utf8)
    await #expect(throws: SSHCapabilityLaunchResolverError.manualConfigDrift) {
      try await SSHCapabilityProcessAdapter().run(prepared)
    }
    try "Host target\n".write(to: root, atomically: true, encoding: .utf8)
    await #expect(throws: SSHCapabilityLaunchResolverError.manualConfigDrift) {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }
  }

  @Test func successfulManualResolutionRejectsConfigAndEnvironmentRetargeting() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write(
      "manual-one-shot.conf", "Host target\n  HostName 127.0.0.1\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation, root: root, fixture: fixture)
    defer { try? resolved.cleanup() }

    try "Host target\n  HostName 127.0.0.2\n".write(
      to: root, atomically: true, encoding: .utf8)
    var changedEnvironment = fixture.environment
    changedEnvironment["LANG"] = "fr_FR.UTF-8"
    await #expect(throws: SSHCapabilityLaunchResolverError.generationAlreadyResolved) {
      try await resolver.resolve(
        paneContentID: "generation-latch",
        generation: generation,
        launchIdentity: .manual(SSHHostIntent(rawHost: "different-target")),
        userConfigURL: root,
        systemConfigURL: nil,
        capturedEnvironment: changedEnvironment,
        temporaryDirectoryURL: fixture.snapshots
      )
    }
    #expect(resolved.effectiveConfiguration?.hostName == "127.0.0.1")
  }

  @Test func successfulProfileResolutionRejectsProfileRetargeting() async throws {
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let firstProfile = try profile(address: "first.example.com")
    let secondProfile = try profile(address: "second.example.com")
    let firstIdentity = try SSHPaneLaunchIdentity(profile: firstProfile)
    let first = try await resolver.resolve(
      paneContentID: "profile-one-shot",
      generation: generation,
      launchIdentity: firstIdentity,
      userConfigURL: nil,
      systemConfigURL: nil,
      capturedEnvironment: [:]
    )

    await #expect(throws: SSHCapabilityLaunchResolverError.generationAlreadyResolved) {
      try await resolver.resolve(
        paneContentID: "profile-one-shot",
        generation: generation,
        launchIdentity: SSHPaneLaunchIdentity(profile: secondProfile),
        userConfigURL: nil,
        systemConfigURL: nil,
        capturedEnvironment: ["LANG": "fr_FR.UTF-8"]
      )
    }
    #expect(first.launch.launchIdentity == firstIdentity)
  }

  @Test func endingGenerationRemovesOwnerEntryAndPreventsReuse() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("ended-generation.conf", "Host target\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation, root: root, fixture: fixture)
    let directory = resolved.manualSnapshot!.rootConfigURL.deletingLastPathComponent()
    let prepared = try resolved.prepareDestination(commandKind: .probe)
    #expect(resolver.ownedGenerationCountForTesting == 1)
    #expect(FileManager.default.fileExists(atPath: directory.path))

    resolver.endGeneration(paneContentID: "generation-latch", generation: generation)
    #expect(resolver.ownedGenerationCountForTesting == 0)
    #expect(!FileManager.default.fileExists(atPath: directory.path))

    #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try resolved.prepareDestination(commandKind: .probe)
    }
    await #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try await SSHCapabilityProcessAdapter().run(prepared)
    }
    await #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }

    let fresh = try await resolve(
      resolver,
      generation: SSHCapabilityConnectionGeneration(),
      root: root,
      fixture: fixture
    )
    try fresh.cleanup()
    _ = resolved
  }

  @Test func generationEndRequiresExactPaneAndGenerationKey() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("exact-end.conf", "Host target\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation, root: root, fixture: fixture)
    defer { try? resolved.cleanup() }

    resolver.endGeneration(paneContentID: "different-pane", generation: generation)
    #expect(resolver.ownedGenerationCountForTesting == 1)
    _ = try resolved.prepareDestination(commandKind: .probe)

    resolver.endGeneration(paneContentID: "generation-latch", generation: generation)
    #expect(resolver.ownedGenerationCountForTesting == 0)
    #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try resolved.prepareDestination(commandKind: .probe)
    }
  }

  @Test func generationEndDefersSnapshotRemovalForActiveLease() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("active-end.conf", "Host target\n")
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation, root: root, fixture: fixture)
    let directory = resolved.manualSnapshot!.rootConfigURL.deletingLastPathComponent()
    let prepared = try resolved.prepareDestination(commandKind: .probe)
    let lease = try prepared.authorization.consume()

    resolver.endGeneration(paneContentID: "generation-latch", generation: generation)
    #expect(FileManager.default.fileExists(atPath: directory.path))
    lease?.release()
    #expect(!FileManager.default.fileExists(atPath: directory.path))
    _ = resolved
  }

  @Test func generationEndDuringEvaluationCleansSnapshotAndCannotReturnContract() async throws {
    let fixture = try ConfigFixture()
    let root = try fixture.write("racing-end.conf", "Host target\n")
    let boundary = ResolutionBoundary()
    let resolver = SSHCapabilityLaunchResolver(
      processAdapter: SSHCapabilityProcessAdapter(
        terminationGrace: .milliseconds(30),
        onGroupRelinquished: {},
        signalObserver: { _, _ in },
        onDescriptorCreationBoundary: {
          if boundary.markFirstBoundary() { boundary.allowCreation.wait() }
        }
      ))
    let generation = SSHCapabilityConnectionGeneration()
    let resolution = Task {
      try await resolve(resolver, generation: generation, root: root, fixture: fixture)
    }
    for _ in 0..<200 where !boundary.didReachBoundary {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(boundary.didReachBoundary)
    defer { boundary.allowCreation.signal() }
    let directories = try FileManager.default.contentsOfDirectory(
      at: fixture.snapshots,
      includingPropertiesForKeys: nil
    )
    #expect(directories.count == 1)

    resolver.endGeneration(paneContentID: "generation-latch", generation: generation)
    #expect(FileManager.default.fileExists(atPath: directories[0].path))
    boundary.allowCreation.signal()
    await #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try await resolution.value
    }
    #expect(!FileManager.default.fileExists(atPath: directories[0].path))
  }

  private func resolve(
    _ resolver: SSHCapabilityLaunchResolver,
    generation: SSHCapabilityConnectionGeneration,
    root: URL,
    fixture: ConfigFixture
  ) async throws -> SSHCapabilityResolvedContract {
    try await resolver.resolve(
      paneContentID: "generation-latch",
      generation: generation,
      launchIdentity: .manual(SSHHostIntent(rawHost: "target")),
      userConfigURL: root,
      systemConfigURL: nil,
      capturedEnvironment: fixture.environment,
      temporaryDirectoryURL: fixture.snapshots
    )
  }

  private func profile(address: String) throws -> SSHProfile {
    try SSHProfile(
      displayName: address,
      address: address,
      authenticationMode: .interactive,
      createdAt: .init(timeIntervalSince1970: 0),
      updatedAt: .init(timeIntervalSince1970: 0)
    )
  }
}

private final class ResolutionBoundary: @unchecked Sendable {
  let allowCreation = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var reachedBoundary = false

  var didReachBoundary: Bool { lock.withLock { reachedBoundary } }

  func markFirstBoundary() -> Bool {
    lock.withLock {
      guard !reachedBoundary else { return false }
      reachedBoundary = true
      return true
    }
  }
}
