import Foundation
import IbudoCore
import Testing

@Suite("SSHTerminalPaneContractSwiftPMTests")
struct SSHTerminalPaneContractSwiftPMTests {
  private static let resource = ServerSSHConnectionResource(
    owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
    generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)

  private static func row(_ context: SSHTerminalPaneContext) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(context)) as? [String: Any])
  }

  @Test
  func serverOwnedKeysAreReadFromTheRowAndNeverEncoded() throws {
    let json = """
      {
        "launchIdentity": \(String(decoding: try JSONEncoder().encode(SSHPaneLaunchIdentity.testProfile(address: "prod-web")), as: UTF8.self)),
        "serverResource": \(String(decoding: try JSONEncoder().encode(Self.resource), as: UTF8.self)),
        "connection": {"state": "failed", "error": "launch_failed"}
      }
      """.data(using: .utf8)!
    let context = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: json)
    #expect(context.serverResource == Self.resource)
    #expect(context.connection == SSHConnectionRowState(state: .failed, error: "launch_failed"))
    let encoded = try Self.row(context)
    #expect(encoded["serverResource"] == nil)
    #expect(encoded["connection"] == nil)
  }

  @Test
  func connectionStateMapsToProcessStateAndReconnect() {
    func context(_ connection: SSHConnectionRowState?, resource: Bool = true) -> SSHTerminalPaneContext {
      SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod-web"),
        serverResource: resource ? Self.resource : nil, connection: connection)
    }
    let cases: [(SSHConnectionRowState, SSHProcessState, Bool)] = [
      (.init(state: .accepted), .launching, false),
      (.init(state: .authenticating), .launching, false),
      (.init(state: .connected), .running, false),
      (.init(state: .failed, error: "launch_failed"), .launchFailed, true),
      (.init(state: .lost, error: "server_restarted"), .exited, true),
      (.init(state: .disconnected, exitCode: 255), .exited, true),
      (.init(state: .disconnected, exitCode: 0), .exited, false),
    ]
    for (connection, process, reconnect) in cases {
      #expect(connection.processState == process)
      #expect(context(connection).canReconnect == reconnect, "\(connection.state)")
    }
    #expect(context(nil, resource: false).canReconnect)
  }

  @Test
  func sshPaneContextKeepsRemoteStateSeparateFromLocalTerminalCWD() {
    let intent = SSHPaneLaunchIdentity.testProfile(address: "prod-web")
    let context = SSHTerminalPaneContext(
      launchIdentity: intent,
      requestedRemoteCWD: RemoteLocation(
        authority: "prod-web",
        path: "/srv/app",
        trust: .requested
      ),
      titleMetadata: TerminalTitleMetadata(programTitle: "ssh")
    )

    #expect(context.launchIdentity == intent)
    #expect(context.resolvedDisplayLabel == "prod-web")
    #expect(context.requestedRemoteCWD?.path == "/srv/app")
    #expect(context.reportedRemoteCWD == nil)
    #expect(context.effectiveRemoteCWD?.path == "/srv/app")
    #expect(context.effectiveRemoteCWD?.trust == .requested)
    #expect(context.remoteCapabilitySessionID == nil)
    #expect(context.remoteCapabilityState == .notStarted)
    #expect(context.processState == .notStarted)
    #expect(context.startupIntent == .sshSession)
    #expect(context.titleMetadata.programTitle == "ssh")
  }

  @Test
  func sshPaneContextCodableRoundTripsFreshReconnectState() throws {
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod-web"),
      requestedRemoteCWD: RemoteLocation(
        scheme: .ssh,
        authority: "prod-web",
        path: "/srv/app",
        trust: .requested
      )
    )

    let data = try JSONEncoder().encode(context)
    let decoded = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)

    #expect(decoded == context)
    #expect(decoded.reportedRemoteCWD == nil)
    #expect(decoded.remoteCapabilityState == .notStarted)
  }

  @Test
  func sshPaneContextDecodesMissingKeysWithFreshReconnectDefaults() throws {
    let data = """
      {
        "launchIdentity": \(String(decoding: try JSONEncoder().encode(SSHPaneLaunchIdentity.testProfile(address: "prod-web")), as: UTF8.self)),
        "resolvedDisplayLabel": "prod-web"
      }
      """.data(using: .utf8)!

    let context = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)

    #expect(context.launchIdentity == SSHPaneLaunchIdentity.testProfile(address: "prod-web"))
    #expect(context.requestedRemoteCWD == nil)
    #expect(context.reportedRemoteCWD == nil)
    #expect(context.remoteCapabilitySessionID == nil)
    #expect(context.remoteCapabilityState == .notStarted)
    #expect(context.processState == .notStarted)
    #expect(context.titleMetadata == TerminalTitleMetadata())
    #expect(context.startupIntent == .sshSession)
  }

  @Test
  func sshPaneContextDecodesRequestedRemoteCWDWithDefaultScheme() throws {
    let data = """
      {
        "launchIdentity": \(String(decoding: try JSONEncoder().encode(SSHPaneLaunchIdentity.testProfile(address: "prod-web")), as: UTF8.self)),
        "requestedRemoteCWD": {
          "authority": "prod-web",
          "path": "/srv/app",
          "trust": "requested"
        }
      }
      """.data(using: .utf8)!

    let context = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)

    #expect(context.requestedRemoteCWD?.scheme == .ssh)
    #expect(context.requestedRemoteCWD?.authority == "prod-web")
    #expect(context.requestedRemoteCWD?.path == "/srv/app")
    #expect(context.requestedRemoteCWD?.trust == .requested)
  }

  @Test
  func sshPaneContextUsesReportedRemoteCWDWithoutChangingTrust() {
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod-web"),
      requestedRemoteCWD: RemoteLocation(
        authority: "prod-web",
        path: "/srv/app",
        trust: .requested
      ),
      reportedRemoteCWD: RemoteLocation(
        authority: "prod-web",
        path: "/srv/app/current",
        trust: .reported
      )
    )

    #expect(context.effectiveRemoteCWD?.path == "/srv/app/current")
    #expect(context.effectiveRemoteCWD?.trust == .reported)
  }

  @Test
  func sshPaneContextProjectsOnlyTrustedReportedRemoteCWD() {
    let requested = RemoteLocation(authority: "prod", path: "/requested", trust: .requested)
    let untrusted = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
      requestedRemoteCWD: requested,
      reportedRemoteCWD: RemoteLocation(
        authority: "prod", path: "/untrusted", trust: .untrusted
      )
    )

    #expect(untrusted.trustedReportedRemoteCWD == nil)
    #expect(untrusted.effectiveRemoteCWD == requested)
  }

  @Test
  func sshPaneContextCodableStripsLiveReportedStateAndDiscardsLegacyValue() throws {
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
      requestedRemoteCWD: RemoteLocation(
        authority: "prod", path: "/requested", trust: .requested
      ),
      reportedRemoteCWD: RemoteLocation(
        authority: "prod", path: "/reported", trust: .reported
      ),
      remoteCapabilitySessionID: "live-session"
    )
    let encoded = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)

    #expect(!encoded.contains("reportedRemoteCWD"))
    #expect(!encoded.contains("live-session"))

    let legacy = """
      {
        "launchIdentity": \(String(decoding: try JSONEncoder().encode(SSHPaneLaunchIdentity.testProfile(address: "prod")), as: UTF8.self)),
        "reportedRemoteCWD":{
          "scheme":"ssh","authority":"prod","path":"/legacy","trust":"reported"
        }
      }
      """.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: legacy)
    #expect(decoded.reportedRemoteCWD == nil)
    #expect(decoded.trustedReportedRemoteCWD == nil)
  }

  @Test
  func requestedRemoteCWDRejectsNonRequestedTrustAcrossRuntimeAndCodable() throws {
    for trust in [RemoteLocationTrust.untrusted, .reported] {
      let data = """
        {
          "launchIdentity": \(String(decoding: try JSONEncoder().encode(SSHPaneLaunchIdentity.testProfile(address: "prod")), as: UTF8.self)),
          "requestedRemoteCWD":{
            "scheme":"ssh","authority":"prod","path":"/confused","trust":"\(trust.rawValue)"
          }
        }
        """.data(using: .utf8)!
      let decoded = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)
      #expect(decoded.requestedRemoteCWD == nil)
      #expect(decoded.effectiveRemoteCWD == nil)
    }

    var context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"))
    context.requestedRemoteCWD = RemoteLocation(
      authority: "prod", path: "/confused", trust: .reported
    )
    let encoded = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
    #expect(context.requestedRemoteCWD == nil)
    #expect(context.effectiveRemoteCWD == nil)
    #expect(!encoded.contains("requestedRemoteCWD"))
  }

  @Test
  func helperFallbackCWDWinsOverReportedAndRequestedAndIsNeverEncoded() throws {
    let identity = SSHPaneLaunchIdentity.testProfile(address: "prod")
    var context = SSHTerminalPaneContext(
      launchIdentity: identity,
      requestedRemoteCWD: RemoteLocation(authority: "prod", path: "/requested", trust: .requested),
      reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/reported", trust: .reported)
    )
    #expect(context.effectiveRemoteCWD?.path == "/reported")

    context.fallbackRemoteCWD = RemoteLocation(helperFallbackPath: "/subshell", launchIdentity: identity)
    #expect(context.effectiveRemoteCWD?.path == "/subshell")
    #expect(context.trustedReportedRemoteCWD?.path == "/subshell")
    #expect(context.effectiveRemoteCWD?.authority == "prod")
    #expect(!String(decoding: try JSONEncoder().encode(context), as: UTF8.self).contains("subshell"))

    context.fallbackRemoteCWD = nil
    #expect(context.effectiveRemoteCWD?.path == "/reported")

    context.fallbackRemoteCWD = RemoteLocation(authority: "prod", path: "/untrusted", trust: .untrusted)
    #expect(context.effectiveRemoteCWD?.path == "/reported")
  }
}
