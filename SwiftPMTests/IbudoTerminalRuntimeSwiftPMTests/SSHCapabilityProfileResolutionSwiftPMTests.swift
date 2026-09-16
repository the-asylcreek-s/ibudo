import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct SSHCapabilityProfileResolutionSwiftPMTests {
  @Test func profileResolutionSkipsEvaluationAndUsesMinimalEnvironment() async throws {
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
      capturedEnvironment: ["SECRET": "removed", "SSH_AUTH_SOCK": "/removed/agent"]
    )

    let prepared = try resolved.prepareDestination(commandKind: .probe)
    #expect(Array(prepared.arguments.prefix(2)) == ["-F", "/dev/null"])
    #expect(prepared.environment["SECRET"] == nil)
    #expect(prepared.environment["SSH_AUTH_SOCK"] == nil)
    #expect(prepared.environment["PATH"] == SSHCapabilityEnvironmentPolicy.systemPath)
  }

  @Test func profileSpawnAuthorizationCannotBeReused() async throws {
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
      capturedEnvironment: [:]
    )
    let profilePrepared = try profileResolved.prepareDestination(commandKind: .probe)
    _ = try await SSHCapabilityProcessAdapter().run(profilePrepared)
    await #expect(throws: SSHCapabilitySpawnAuthorizationError.alreadyConsumed) {
      try await SSHCapabilityProcessAdapter().run(profilePrepared)
    }
  }

}
