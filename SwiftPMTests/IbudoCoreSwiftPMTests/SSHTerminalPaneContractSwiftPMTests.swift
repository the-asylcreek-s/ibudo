import Foundation
import IbudoCore
import Testing

@Suite("SSHTerminalPaneContractSwiftPMTests")
struct SSHTerminalPaneContractSwiftPMTests {
  @Test
  func managedResourceSurvivesCodableWithoutPersistingHelperState() throws {
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod-web"),
      remoteCapabilitySessionID: "live-helper-session", remoteCapabilityState: .unavailable,
      serverResource: resource, closePending: true)
    let data = try JSONEncoder().encode(context)
    let restored = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)
    #expect(restored.serverResource == resource)
    #expect(restored.closePending)
    #expect(restored.remoteCapabilitySessionID == nil)
    #expect(restored.remoteCapabilityState == .notStarted)
    #expect(!String(decoding: data, as: UTF8.self).contains("live-helper-session"))
  }

  @Test
  func pendingCloseSurvivesCodableWithOriginalOperation() throws {
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let context = SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod-web"),
      pendingServerConnection: operation, closePending: true)
    let restored = try JSONDecoder().decode(
      SSHTerminalPaneContext.self, from: JSONEncoder().encode(context))
    #expect(restored.pendingServerConnection == operation)
    #expect(restored.closePending)
    #expect(restored.serverResource == nil)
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
    #expect(!context.closePending)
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
    #expect(!context.closePending)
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
}
