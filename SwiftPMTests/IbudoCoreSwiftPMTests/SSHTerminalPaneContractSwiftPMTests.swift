import Foundation
import IbudoCore
import Testing

@Suite("SSHTerminalPaneContractSwiftPMTests")
struct SSHTerminalPaneContractSwiftPMTests {
  @Test
  func sshPaneContextKeepsRemoteStateSeparateFromLocalTerminalCWD() {
    let intent = SSHHostIntent(rawHost: "prod-web")
    let context = SSHTerminalPaneContext(
      hostIntent: intent,
      requestedRemoteCWD: RemoteLocation(
        authority: "prod-web",
        path: "/srv/app",
        trust: .requested
      ),
      titleMetadata: TerminalTitleMetadata(programTitle: "ssh")
    )

    #expect(context.launchIdentity == .manual(intent))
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
  func sshHostIntentPreservesOpenSSHHostAndNormalizesOnlyDisplayLabel() {
    let intent = SSHHostIntent(
      rawHost: "  deploy@prod-web  ",
      requestedUser: "deploy",
      requestedHost: "prod-web"
    )

    #expect(intent.rawHost == "  deploy@prod-web  ")
    #expect(intent.displayLabel == "deploy@prod-web")
  }

  @Test
  func sshPaneContextCodableRoundTripsFreshReconnectState() throws {
    let context = SSHTerminalPaneContext(
      hostIntent: SSHHostIntent(rawHost: "prod-web"),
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
        "hostIntent": {
          "rawHost": "prod-web"
        },
        "resolvedDisplayLabel": "prod-web"
      }
      """.data(using: .utf8)!

    let context = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)

    guard case .manual(let intent) = context.launchIdentity else {
      Issue.record("Expected legacy host intent to decode as a manual launch")
      return
    }
    #expect(intent.rawHost == "prod-web")
    #expect(intent.requestedOptions.isEmpty)
    #expect(intent.hostKeyPolicy == .openSSHDefault)
    #expect(intent.agentPolicy == .openSSHDefault)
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
        "hostIntent": {
          "rawHost": "prod-web"
        },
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
      hostIntent: SSHHostIntent(rawHost: "prod-web"),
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
      hostIntent: SSHHostIntent(rawHost: "prod"),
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
      hostIntent: SSHHostIntent(rawHost: "prod"),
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
        "hostIntent":{"rawHost":"prod"},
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
          "hostIntent":{"rawHost":"prod"},
          "requestedRemoteCWD":{
            "scheme":"ssh","authority":"prod","path":"/confused","trust":"\(trust.rawValue)"
          }
        }
        """.data(using: .utf8)!
      let decoded = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)
      #expect(decoded.requestedRemoteCWD == nil)
      #expect(decoded.effectiveRemoteCWD == nil)
    }

    var context = SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod"))
    context.requestedRemoteCWD = RemoteLocation(
      authority: "prod", path: "/confused", trust: .reported
    )
    let encoded = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
    #expect(context.requestedRemoteCWD == nil)
    #expect(context.effectiveRemoteCWD == nil)
    #expect(!encoded.contains("requestedRemoteCWD"))
  }
}
