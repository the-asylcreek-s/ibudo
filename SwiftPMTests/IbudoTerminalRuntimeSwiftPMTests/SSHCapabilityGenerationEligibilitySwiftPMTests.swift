import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSH capability generation eligibility")
struct SSHCapabilityGenerationEligibilitySwiftPMTests {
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
      capturedEnvironment: [:]
    )

    await #expect(throws: SSHCapabilityLaunchResolverError.generationAlreadyResolved) {
      try await resolver.resolve(
        paneContentID: "profile-one-shot",
        generation: generation,
        launchIdentity: SSHPaneLaunchIdentity(profile: secondProfile),
        capturedEnvironment: ["LANG": "fr_FR.UTF-8"]
      )
    }
    #expect(first.launch.launchIdentity == firstIdentity)
  }

  @Test func endingGenerationRemovesOwnerEntryAndPreventsReuse() async throws {
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation)
    let prepared = try resolved.prepareDestination(commandKind: .probe)
    #expect(resolver.ownedGenerationCountForTesting == 1)

    resolver.endGeneration(paneContentID: "generation-latch", generation: generation)
    #expect(resolver.ownedGenerationCountForTesting == 0)

    #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try resolved.prepareDestination(commandKind: .probe)
    }
    await #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try await SSHCapabilityProcessAdapter().run(prepared)
    }
    await #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try await resolve(resolver, generation: generation)
    }

    let fresh = try await resolve(
      resolver,
      generation: SSHCapabilityConnectionGeneration()
    )
    _ = try fresh.prepareDestination(commandKind: .probe)
  }

  @Test func generationEndRequiresExactPaneAndGenerationKey() async throws {
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    let resolved = try await resolve(
      resolver, generation: generation)

    resolver.endGeneration(paneContentID: "different-pane", generation: generation)
    #expect(resolver.ownedGenerationCountForTesting == 1)
    _ = try resolved.prepareDestination(commandKind: .probe)

    resolver.endGeneration(paneContentID: "generation-latch", generation: generation)
    #expect(resolver.ownedGenerationCountForTesting == 0)
    #expect(throws: SSHCapabilityLaunchResolverError.generationEnded) {
      try resolved.prepareDestination(commandKind: .probe)
    }
  }

  private func resolve(
    _ resolver: SSHCapabilityLaunchResolver,
    generation: SSHCapabilityConnectionGeneration
  ) async throws -> SSHCapabilityResolvedContract {
    try await resolver.resolve(
      paneContentID: "generation-latch", generation: generation,
      launchIdentity: .testProfile(address: "target"), capturedEnvironment: [:])
  }

  private func profile(address: String) throws -> SSHProfile {
    try SSHProfile(
      displayName: address, address: address,
      createdAt: .init(timeIntervalSince1970: 0), updatedAt: .init(timeIntervalSince1970: 0))
  }

  @Test func resolvingGenerationRejectsIdentityMismatch() throws {
    let binding = SSHCapabilityGenerationEligibility.Binding(
      launchIdentity: .testProfile(address: "first"), capturedEnvironment: [:])
    let eligibility = SSHCapabilityGenerationEligibility(binding: binding)
    #expect(throws: SSHCapabilityLaunchResolverError.generationIdentityMismatch) {
      try eligibility.rejectRepeatedResolution(
        binding: .init(
          launchIdentity: .testProfile(address: "second"), capturedEnvironment: [:]))
    }
    try eligibility.finishResolution()
    try eligibility.ensureEligible()
  }
}
