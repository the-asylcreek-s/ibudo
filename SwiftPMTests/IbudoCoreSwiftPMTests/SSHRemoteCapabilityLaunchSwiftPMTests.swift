import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteCapabilityLaunchSwiftPMTests")
struct SSHRemoteCapabilityLaunchSwiftPMTests {
  private let safetyOptions = [
    "BatchMode=yes", "RequestTTY=no", "ControlMaster=no", "ControlPath=none",
    "ControlPersist=no", "ProxyJump=none", "ProxyCommand=none", "ForwardAgent=no",
    "ForwardX11=no", "ClearAllForwardings=yes", "Tunnel=no", "PermitLocalCommand=no",
    "RemoteCommand=none", "AddKeysToAgent=no",
  ]

  @Test
  func capabilityGenerationIsOpaqueAndDistinctFromProcessGeneration() {
    let first = SSHCapabilityConnectionGeneration()
    let second = SSHCapabilityConnectionGeneration()

    #expect(first != second)
    #expect(String(describing: first).contains("SSHCapabilityConnectionGeneration"))
  }

  @Test
  func processIdentityBindsEachRoleToPaneAndCapabilityGeneration() {
    let generation = SSHCapabilityConnectionGeneration()
    let primary = SSHCapabilityProcessIdentity(
      paneContentID: "pane-1",
      generation: generation,
      role: .primary
    )
    let filesystem = SSHCapabilityProcessIdentity(
      paneContentID: "pane-1",
      generation: generation,
      role: .filesystem
    )

    #expect(primary != filesystem)
    #expect(primary.generation == generation)
  }

  @Test
  func agentAuthenticationPolicyFollowsTypedLaunchIdentity() throws {
    #expect(
      SSHCapabilityAgentAuthenticationPolicy.resolve(
        for: SSHPaneLaunchIdentity.testProfile(address: "prod")
      ) == .allowed
    )
    let interactive = try SSHProfile(
      displayName: "Production",
      address: "prod.example.com",
      authenticationMode: .interactive,
      createdAt: .init(timeIntervalSince1970: 0),
      updatedAt: .init(timeIntervalSince1970: 0)
    )
    let interactiveIdentity = try SSHPaneLaunchIdentity(profile: interactive)
    #expect(
      SSHCapabilityAgentAuthenticationPolicy.resolve(
        for: interactiveIdentity
      ) == .disabled
    )
  }

  @Test
  func profileDestinationStartsWithNullConfigAndIgnoresInteractiveLocalOptions() throws {
    let profile = try SSHProfile(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/prod")],
      supportedOptions: try SSHProfileOptions(
        addKeysToAgent: .confirm,
        permitLocalCommand: .yes,
        localCommand: "notify-ready"
      ),
      createdAt: .init(timeIntervalSince1970: 0),
      updatedAt: .init(timeIntervalSince1970: 0)
    )
    let launch = try ResolvedSSHCapabilityLaunch.resolve(
      paneContentID: "pane-1",
      connectionGeneration: SSHCapabilityConnectionGeneration(),
      launchIdentity: SSHPaneLaunchIdentity(profile: profile)
    )
    let invocation = try SSHCapabilityArgvBuilder().buildHelperInvocation(
      for: launch,
      transport: .filesystem
    )

    #expect(Array(invocation.arguments.prefix(2)) == ["-F", "/dev/null"])
    #expect(optionValues(in: invocation.arguments) == safetyOptions)
    #expect(invocation.arguments.contains("IdentitiesOnly=yes") == false)
    #expect(invocation.arguments.contains(where: { $0.contains("notify-ready") }) == false)
    #expect(
      invocation.arguments.suffix(5) == [
        "ibudo-remote", "serve", "--stdio", "--transport", "filesystem",
      ])
  }

  @Test
  func environmentPoliciesRemovePromptAndAppOwnedInputs() {
    let source = [
      "HOME": "/Users/example", "USER": "example", "LOGNAME": "example",
      "PATH": "/custom/bin", "LANG": "en_US.UTF-8", "SSH_AUTH_SOCK": "/agent",
      "SSH_ASKPASS": "/bad", "SSH_ASKPASS_REQUIRE": "force",
      "IBUDO_LOCAL_CONTROL_SOCKET": "/local", "IBUDO_SSH_CREDENTIAL": "secret",
      "IBUDO_USER_DEFINED": "preserved-too",
      "OTHER": "preserved",
    ]

    let profile = SSHCapabilityEnvironmentPolicy.profile(
      captured: source,
      agentAuthentication: .disabled
    )
    #expect(
      profile == [
        "HOME": "/Users/example", "USER": "example", "LOGNAME": "example",
        "PATH": SSHCapabilityEnvironmentPolicy.systemPath,
        "LANG": "en_US.UTF-8", "SSH_ASKPASS_REQUIRE": "never",
      ])
  }

  @Test
  func processRolesAndCommandKindsRemainTyped() {
    #expect(
      SSHCapabilityProcessRole.allCases == [
        .evaluation, .probe, .upload, .bootstrap, .cleanup, .primary, .filesystem,
      ])
    #expect(
      SSHCapabilityDestinationCommandKind.allCases.map(\.role) == [
        .probe, .upload, .bootstrap, .cleanup, .primary, .filesystem,
      ])
  }

  @Test
  func deferredRolesProduceNonExecutableBaseArgvWithoutRemoteCommands() throws {
    let launch = try resolvedProfileLaunch(SSHPaneLaunchIdentity.testProfile(address: "prod"))
    for kind in [
      SSHCapabilityDestinationCommandKind.probe, .upload, .bootstrap, .cleanup,
    ] {
      let destination = try SSHCapabilityArgvBuilder().buildDestinationArgv(
        for: launch, commandKind: kind
      )
      #expect(destination.commandKind == kind)
      #expect(destination.arguments.last == "prod")
      #expect(!destination.arguments.contains("sh"))
      #expect(!destination.arguments.contains("ibudo-remote"))
    }
  }

  @Test
  func helperInvocationsAppendOnlyTheExactTransportCommand() throws {
    let launch = try resolvedProfileLaunch(SSHPaneLaunchIdentity.testProfile(address: "prod"))
    let builder = SSHCapabilityArgvBuilder()

    #expect(
      try builder.buildHelperInvocation(for: launch, transport: .primary).arguments.suffix(5)
        == ["ibudo-remote", "serve", "--stdio", "--transport", "primary"])
    #expect(
      try builder.buildHelperInvocation(for: launch, transport: .filesystem).arguments.suffix(5)
        == ["ibudo-remote", "serve", "--stdio", "--transport", "filesystem"])
  }

  private func resolvedProfileLaunch(
    _ identity: SSHPaneLaunchIdentity
  ) throws -> ResolvedSSHCapabilityLaunch {
    try ResolvedSSHCapabilityLaunch.resolve(
      paneContentID: "pane-1",
      connectionGeneration: SSHCapabilityConnectionGeneration(),
      launchIdentity: identity
    )
  }

  private func optionValues(in arguments: [String]) -> [String] {
    arguments.enumerated().compactMap { index, argument in
      guard argument == "-o", arguments.indices.contains(index + 1) else { return nil }
      return arguments[index + 1]
    }.filter { safetyOptions.contains($0) }
  }
}
