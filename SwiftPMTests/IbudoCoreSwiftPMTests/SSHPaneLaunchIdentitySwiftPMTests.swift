import Foundation
import IbudoCore
import Testing

@Suite("SSHPaneLaunchIdentitySwiftPMTests")
struct SSHPaneLaunchIdentitySwiftPMTests {
  @Test
  func sessionNameSurvivesRestoreAndFeedsRemotePaneLabels() throws {
    let profile = try SSHProfile(displayName: "My server", address: "192.0.2.10",
      createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let restored = try JSONDecoder().decode(SSHPaneLaunchIdentity.self, from: JSONEncoder().encode(identity))
    #expect(restored.displayLabel == "My server")
    #expect(SSHTerminalPaneContext(launchIdentity: restored).resolvedDisplayLabel == "My server")
    let file = try RemoteFileLocation(sourcePaneContentID: "ssh", launchIdentity: restored,
      rootPath: "/docs", path: "/docs/file")
    #expect(file.sourceLabel == "My server")
    #expect(try SSHArgvBuilder().buildInvocation(for: restored).arguments.last == "192.0.2.10")
  }

  @Test
  func legacySnapshotWithoutNameStillDecodesAndMatchesTheSameConnection() throws {
    let profile = try SSHProfile(displayName: "My server", address: "192.0.2.10",
      createdAt: .distantPast, updatedAt: .distantPast)
    let snapshot = try SSHProfileLaunchSnapshot(profile: profile)
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
    object.removeValue(forKey: "displayName")
    let legacy = try JSONDecoder().decode(SSHProfileLaunchSnapshot.self,
      from: JSONSerialization.data(withJSONObject: object))
    #expect(legacy.displayName == nil)
    #expect(legacy == snapshot)
    object["displayName"] = "Renamed server"
    let renamed = try JSONDecoder().decode(SSHProfileLaunchSnapshot.self,
      from: JSONSerialization.data(withJSONObject: object))
    #expect(renamed.displayName == "Renamed server")
    #expect(renamed == snapshot)
  }

  @Test
  func knownHostsPathWithSpacesSurvivesOpenSSHOptionParsing() throws {
    for path in [
      "~/Library/Application Support/known_hosts",
      "~/Library/App\" x/known_hosts",
      "~/Library/App\\ x/known_hosts",
      "~/a'b/known_hosts",
    ] {
      let profile = try SSHProfile(
        displayName: "Coder", address: "example.com",
        supportedOptions: SSHProfileOptions(userKnownHostsFile: path),
        createdAt: .distantPast, updatedAt: .distantPast)
      let invocation = try SSHArgvBuilder().buildInvocation(
        for: SSHPaneLaunchIdentity(profile: profile))
      let process = Process()
      process.executableURL = URL(fileURLWithPath: invocation.executable)
      process.arguments = ["-F", "/dev/null"] + Array(invocation.arguments.dropLast())
        + ["-vvv", "-o", "ProxyCommand=/usr/bin/false", profile.address]
      let errors = Pipe()
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = errors
      try process.run()
      process.waitUntilExit()
      let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      let displayedPath = path.replacingOccurrences(of: "\\", with: "\\\\")
      #expect(output.contains("expanded UserKnownHostsFile '\(displayedPath)' ->"))
    }
  }

  @Test
  func coderOptionsReachMasterInvocationAndSnapshotRoundTrip() throws {
    let command = "/opt/homebrew/bin/coder --global-config \"/Users/me/Library/Application Support/coderv2\" ssh --stdio %h"
    let profile = try SSHProfile(
      displayName: "Coder", address: "workspace.coder",
      supportedOptions: SSHProfileOptions(
        proxyCommand: command, connectTimeout: 0, strictHostKeyChecking: .no,
        userKnownHostsFile: "/dev/null", logLevel: .error),
      createdAt: .distantPast, updatedAt: .distantPast)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let decoded = try JSONDecoder().decode(
      SSHPaneLaunchIdentity.self, from: JSONEncoder().encode(identity))
    #expect(decoded == identity)
    let arguments = try SSHArgvBuilder().buildInvocation(for: decoded).arguments
    #expect(arguments.contains("ProxyCommand=\(command)"))
    #expect(arguments.contains("ConnectTimeout=0"))
    #expect(arguments.contains("StrictHostKeyChecking=no"))
    #expect(arguments.contains("UserKnownHostsFile=/dev/null"))
    #expect(arguments.contains("LogLevel=error"))
  }

  @Test
  func profileSnapshotPreservesNameAndUnsetValuesWithoutCopyingSecrets() throws {
    let profileID = try #require(UUID(uuidString: "A6C24E85-1D43-4B74-915E-2C8993F9A103"))
    let credentialID = try #require(UUID(uuidString: "5BF10DAB-C605-4D69-85A9-F11B034008EB"))
    let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
    let lastSuccessfulConnectionAt = Date(timeIntervalSince1970: 1_700_000_100)
    let lastLaunchAttemptAt = Date(timeIntervalSince1970: 1_700_000_200)
    let provenance = try SSHProfileSourceProvenance(
      sourceID: "user-config",
      hostSelector: "prod-alias",
      declaration: SSHSourceSpan(sourceID: "user-config", startLine: 1, endLine: 2),
      importerVersion: 1
    )
    let profile = try SSHProfile(
      id: profileID,
      profileRevision: 7,
      displayName: "Production",
      address: "prod.example.com",
      username: nil,
      port: nil,
      authenticationMode: .interactive,
      identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/prod")],
      supportedOptions: try SSHProfileOptions(identitiesOnly: .yes),
      credentialLinks: [
        SSHProfileCredentialLink(
          purpose: .loginPassword, credentialID: SSHCredentialID(credentialID))
      ],
      tags: ["critical"],
      isFavorite: true,
      sourceProvenance: provenance,
      createdAt: createdAt,
      updatedAt: createdAt,
      lastSuccessfulConnectionAt: lastSuccessfulConnectionAt,
      lastLaunchAttemptAt: lastLaunchAttemptAt
    )

    let expectedOptions = try SSHProfileOptions(identitiesOnly: .yes)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    guard case .profile(let capturedID, let revision, let snapshot) = identity else {
      Issue.record("Expected profile launch identity")
      return
    }

    #expect(capturedID == profileID)
    #expect(revision.rawValue == 7)
    #expect(snapshot.address == "prod.example.com")
    #expect(snapshot.username == nil)
    #expect(snapshot.port == nil)
    #expect(snapshot.authenticationMode == .interactive)
    #expect(snapshot.identityFileReferences.map(\.path) == ["~/.ssh/prod"])
    #expect(snapshot.supportedOptions == expectedOptions)
    #expect(profile.displayName == "Production")
    #expect(profile.credentialLinks.count == 1)
    #expect(profile.tags == ["critical"])
    #expect(profile.isFavorite)
    #expect(profile.sourceProvenance == provenance)
    #expect(profile.lastSuccessfulConnectionAt == lastSuccessfulConnectionAt)
    #expect(profile.lastLaunchAttemptAt == lastLaunchAttemptAt)

    let encoded = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
    #expect(encoded.contains("displayName"))
    #expect(!encoded.contains("credentialLinks"))
    #expect(!encoded.contains("tags"))
    #expect(!encoded.contains("isFavorite"))
    #expect(!encoded.contains("sourceProvenance"))
    #expect(!encoded.contains("createdAt"))
    #expect(!encoded.contains("updatedAt"))
    #expect(!encoded.contains("lastSuccessfulConnectionAt"))
    #expect(!encoded.contains("lastLaunchAttemptAt"))
  }

  @Test
  func profileInvocationUsesIsolatedConfigAndOrderedTypedArguments() throws {
    let profile = try SSHProfile(
      profileRevision: 3,
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [
        try SSHIdentityFileReference(path: "~/.ssh/first key"),
        try SSHIdentityFileReference(path: "~/.ssh/second"),
      ],
      supportedOptions: try SSHProfileOptions(
        identitiesOnly: .yes,
        addKeysToAgent: .confirm,
        setEnv: [
          try SSHEnvironmentAssignment(name: "REGION", value: "west coast"),
          try SSHEnvironmentAssignment(name: "ROLE", value: "api\"v2\\stable"),
        ],
        permitLocalCommand: .yes,
        localCommand: "printf '%s' ready"
      ),
      createdAt: Date(timeIntervalSince1970: 1_700_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let identity = try SSHPaneLaunchIdentity(profile: profile)

    let invocation = try SSHArgvBuilder().buildInvocation(for: identity)

    #expect(
      invocation.arguments == [
        "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=5",
        "-l", "deploy",
        "-p", "2222",
        "-i", "~/.ssh/first key",
        "-i", "~/.ssh/second",
        "-o", "SendEnv=LC_CTYPE",
        "-o", "IdentitiesOnly=yes",
        "-o", "AddKeysToAgent=confirm",
        "-o", "SetEnv=\"REGION=west coast\" \"ROLE=api\\\"v2\\\\stable\"",
        "-o", "PermitLocalCommand=yes",
        "-o", "LocalCommand=printf '%s' ready",
        "prod.example.com",
      ])
  }

  @Test
  func profileInvocationLeavesUsernameAndPortToOpenSSH() throws {
    let profile = try SSHProfile(
      displayName: "Production",
      address: "prod.example.com",
      createdAt: Date(timeIntervalSince1970: 1_700_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    let invocation = try SSHArgvBuilder().buildInvocation(
      for: SSHPaneLaunchIdentity(profile: profile)
    )

    #expect(
      invocation.arguments == [
        "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=5",
        "-o", "SendEnv=LC_CTYPE",
        "prod.example.com",
      ])
    #expect(!invocation.arguments.contains("-l"))
    #expect(!invocation.arguments.contains("-p"))
  }

  @Test func profileInvocationDropsReservedChannelSetEnv() throws {
    let profile = try SSHProfile(
      displayName: "Managed", address: "example.com",
      supportedOptions: SSHProfileOptions(setEnv: [
        SSHEnvironmentAssignment(name: SSHRemoteCWDChannel.environmentName, value: "stale-channel")
      ]),
      createdAt: Date(), updatedAt: Date()
    )
    let invocation = try SSHArgvBuilder().buildInvocation(
      for: SSHPaneLaunchIdentity(profile: profile))
    #expect(!invocation.arguments.joined().contains("stale-channel"))
    #expect(!invocation.arguments.contains(where: { $0.hasPrefix("SetEnv=") }))
  }

  @Test
  func profileInvocationPreservesExplicitLocaleWithoutRuntimeForwarding() throws {
    for localeName in ["LANG", "LC_CTYPE", "LC_ALL"] {
      let profile = try SSHProfile(
        displayName: "Production",
        address: "prod.example.com",
        supportedOptions: try SSHProfileOptions(
          setEnv: [
            try SSHEnvironmentAssignment(name: localeName, value: "en_US.UTF-8")
          ]
        ),
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
      )

      let invocation = try SSHArgvBuilder().buildInvocation(
        for: SSHPaneLaunchIdentity(profile: profile)
      )

      #expect(!invocation.arguments.contains("SendEnv=LC_CTYPE"))
      #expect(invocation.arguments.contains("SetEnv=\"\(localeName)=en_US.UTF-8\""))
    }
  }

  @Test
  func profileIdentityDecodeRejectsZeroPort() throws {
    try Self.expectProfileIdentityDecodeFailure(
      data: Self.profileIdentityData(port: 0)
    )
  }

  @Test
  func profileIdentityDecodeRejectsInvalidUsername() throws {
    try Self.expectProfileIdentityDecodeFailure(
      data: Self.profileIdentityData(username: " deploy")
    )
  }

  @Test
  func profileIdentityDecodeRejectsOverlongAddress() throws {
    try Self.expectProfileIdentityDecodeFailure(
      data: Self.profileIdentityData(
        address: String(repeating: "a", count: SSHProfileLimits.maxAddressLength + 1)
      )
    )
  }

  @Test
  func profileIdentityDecodeRejectsInvalidRevision() throws {
    try Self.expectProfileIdentityDecodeFailure(
      data: Self.profileIdentityData(profileRevision: 0)
    )
  }

  @Test
  func profileIdentityCodableRoundTripsValidatedSnapshot() throws {
    let profile = try SSHProfile(
      profileRevision: 9,
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/prod")],
      supportedOptions: try SSHProfileOptions(identitiesOnly: .yes),
      createdAt: Date(timeIntervalSince1970: 1_700_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let identity = try SSHPaneLaunchIdentity(profile: profile)

    let decoded = try JSONDecoder().decode(
      SSHPaneLaunchIdentity.self,
      from: JSONEncoder().encode(identity)
    )

    #expect(decoded == identity)
  }

  @Test
  func profileRevisionConstructionRejectsValuesOutsideProfileBounds() {
    #expect(throws: SSHProfileValidationError.invalidRevision) {
      try SSHProfileRevision(0)
    }
    #expect(throws: SSHProfileValidationError.invalidRevision) {
      try SSHProfileRevision(UInt64(Int64.max) + 1)
    }
  }

  @Test
  func explicitlyConstructedProfileIdentityPreservesCodableSymmetry() throws {
    let profile = try SSHProfile(
      id: #require(UUID(uuidString: "A6C24E85-1D43-4B74-915E-2C8993F9A103")),
      profileRevision: 5,
      displayName: "Production",
      address: "prod.example.com",
      createdAt: Date(timeIntervalSince1970: 1_700_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let identity = SSHPaneLaunchIdentity.profile(
      profileID: profile.id,
      profileRevision: try SSHProfileRevision(profile.profileRevision),
      snapshot: try SSHProfileLaunchSnapshot(profile: profile)
    )

    let encoded = try JSONEncoder().encode(identity)
    let decoded = try JSONDecoder().decode(SSHPaneLaunchIdentity.self, from: encoded)

    #expect(decoded == identity)
  }

  private static func profileIdentityData(
    profileRevision: UInt64 = 1,
    address: String = "prod.example.com",
    username: String? = nil,
    port: UInt16 = 22
  ) throws -> Data {
    var snapshot: [String: Any] = [
      "address": address,
      "port": port,
      "authenticationMode": "agent_or_default",
      "identityFileReferences": [],
      "supportedOptions": [:],
    ]
    snapshot["username"] = username
    return try JSONSerialization.data(
      withJSONObject: [
        "kind": "profile",
        "profileID": "A6C24E85-1D43-4B74-915E-2C8993F9A103",
        "profileRevision": profileRevision,
        "snapshot": snapshot,
      ]
    )
  }

  private static func expectProfileIdentityDecodeFailure(data: Data) throws {
    do {
      _ = try JSONDecoder().decode(SSHPaneLaunchIdentity.self, from: data)
      Issue.record("Expected invalid profile launch identity decoding to fail")
    } catch {
      return
    }
  }
}
