import Foundation
import IbudoCore
import Testing

@Suite("LocalPortContractSwiftPMTests")
struct LocalPortContractSwiftPMTests {
  @Test
  func statusDiagnosticAndEndpointEnumsUseStableRawValues() {
    #expect(LocalPortScanStatus.allCases.map(\.rawValue) == [
      "idle", "refreshing", "ready", "empty", "failed", "partial", "cancelled",
      "unavailable",
    ])
    #expect(LocalPortEndpointScope.allCases.map(\.rawValue) == [
      "loopback", "wildcard", "interface", "unknown",
    ])
    #expect(LocalPortAddressFamily.allCases.map(\.rawValue) == [
      "ipv4", "ipv6", "hostname", "unknown",
    ])
    #expect(LocalPortDiagnosticCode.allCases.map(\.rawValue) == [
      "ports_scan_unavailable", "ports_scan_spawn_failed", "ports_scan_timeout",
      "ports_scan_cancelled", "ports_scan_output_limit", "ports_scan_parse_failed",
      "ports_scan_command_failed", "ports_metadata_partial", "ports_stale_result_discarded",
    ])
  }

  @Test
  func listenerIdentityUsesPIDWhenAvailable() {
    let first = LocalPortListener(
      port: 3000,
      endpoints: [
        LocalPortEndpoint(address: "127.0.0.1", scope: .loopback)
      ],
      process: LocalPortProcessMetadata(pid: 42, lsofCommandName: "node")
    )
    let equivalent = LocalPortListener(
      port: 3000,
      endpoints: [
        LocalPortEndpoint(address: "0.0.0.0", scope: .wildcard)
      ],
      process: LocalPortProcessMetadata(pid: 42, lsofCommandName: "node")
    )

    #expect(first.transport == .tcp)
    #expect(first.id == equivalent.id)
    #expect(first.id.rawValue == "tcp:3000:pid:42")
  }

  @Test
  func listenerIdentityUsesNormalizedEndpointSetWhenPIDIsMissing() {
    let first = LocalPortListener(
      port: 5173,
      endpoints: [
        LocalPortEndpoint(address: "  ::1  ", scope: .loopback),
        LocalPortEndpoint(address: "127.0.0.1", scope: .loopback),
      ],
      process: LocalPortProcessMetadata()
    )
    let equivalent = LocalPortListener(
      port: 5173,
      endpoints: [
        LocalPortEndpoint(address: "127.0.0.1", scope: .loopback),
        LocalPortEndpoint(address: "::1", scope: .loopback),
      ],
      process: LocalPortProcessMetadata()
    )

    #expect(first.id == equivalent.id)
    #expect(first.id.rawValue == "tcp:5173:endpoints:loopback:unknown:127.0.0.1|loopback:unknown:::1")
  }

  @Test
  func snapshotCodableRoundTripsAndDecodesMissingOptionalFieldsWithDefaults() throws {
    let refreshedAt = Date(timeIntervalSince1970: 1_780_000_000)
    let listener = LocalPortListener(
      port: 8080,
      endpoints: [
        LocalPortEndpoint(bindAddress: "0.0.0.0", addressFamily: .ipv4, scope: .wildcard)
      ],
      process: LocalPortProcessMetadata(
        pid: 812,
        lsofCommandName: "python3",
        executableLabel: "Python",
        commandSummary: "python3 -m http.server 8080",
        quality: .complete
      ),
      firstSeenAt: refreshedAt.addingTimeInterval(-60),
      lastSeenAt: refreshedAt,
      freshness: LocalPortFreshness(refreshedAt: refreshedAt, staleAfter: 5)
    )
    let snapshot = LocalPortSnapshot(
      requestID: LocalPortRequestID("request-1"),
      generation: 12,
      status: .ready,
      scannedAt: refreshedAt,
      listeners: [listener],
      freshness: LocalPortFreshness(refreshedAt: refreshedAt, staleAfter: 10),
      diagnostics: [
        LocalPortDiagnostic(code: .portsMetadataPartial, message: "Some process details missing")
      ]
    )

    let data = try JSONEncoder().encode(snapshot)
    let decoded = try JSONDecoder().decode(LocalPortSnapshot.self, from: data)

    #expect(decoded == snapshot)
    #expect(decoded.requestID == LocalPortRequestID("request-1"))
    #expect(decoded.generation == 12)
    #expect(decoded.scannedAt == refreshedAt)
    #expect(decoded.listeners.first?.firstSeenAt == refreshedAt.addingTimeInterval(-60))
    #expect(decoded.listeners.first?.lastSeenAt == refreshedAt)
    #expect(decoded.listeners.first?.freshness?.isStale(at: refreshedAt.addingTimeInterval(6)) == true)
    #expect(decoded.freshness?.isStale(at: refreshedAt.addingTimeInterval(11)) == true)

    let minimalData = """
      {
        "status": "idle"
      }
      """.data(using: .utf8)!
    let minimal = try JSONDecoder().decode(LocalPortSnapshot.self, from: minimalData)

    #expect(minimal.requestID == nil)
    #expect(minimal.generation == 0)
    #expect(minimal.scannedAt == nil)
    #expect(minimal.status == .idle)
    #expect(minimal.listeners.isEmpty)
    #expect(minimal.freshness == nil)
    #expect(minimal.diagnostics.isEmpty)

    let minimalListener = try JSONDecoder().decode(
      LocalPortListener.self,
      from: #"{"port":8080}"#.data(using: .utf8)!
    )

    #expect(minimalListener.firstSeenAt == nil)
    #expect(minimalListener.lastSeenAt == nil)
    #expect(minimalListener.freshness == nil)
  }

  @Test
  func processMetadataBoundsAndRedactsCommandSummaries() {
    let metadata = LocalPortProcessMetadata(
      pid: 51,
      lsofCommandName: String(repeating: "n", count: LocalPortContractLimits.maxStringLength + 8),
      executableLabel: String(repeating: "e", count: LocalPortContractLimits.maxStringLength + 8),
      commandSummary: "node server.js --token super-secret "
        + String(repeating: "x", count: LocalPortContractLimits.maxStringLength + 8),
      quality: .partial
    )

    #expect(metadata.lsofCommandName?.count == LocalPortContractLimits.maxStringLength)
    #expect(metadata.executableLabel?.count == LocalPortContractLimits.maxStringLength)
    #expect(metadata.commandSummary?.count == LocalPortContractLimits.maxStringLength)
    #expect(metadata.commandSummary?.contains("super-secret") == false)
    #expect(metadata.commandSummary?.contains("<redacted>") == true)
    #expect(metadata.quality == .partial)
  }

  @Test
  func processMetadataRedactsCommonCredentialShapes() {
    let metadata = LocalPortProcessMetadata(
      commandSummary: "env OPENAI_API_KEY=sk-secret node server.js Authorization: Bearer abc123 --api-key secret-value --client-secret clientvalue123 cookie=session",
      quality: .partial
    )
    let cookieHeader = LocalPortProcessMetadata(
      commandSummary: "curl -H Cookie:  session2=secret2 http://localhost",
      quality: .partial
    )

    let summary = metadata.commandSummary ?? ""
    let cookieSummary = cookieHeader.commandSummary ?? ""

    #expect(summary.contains("sk-secret") == false)
    #expect(summary.contains("abc123") == false)
    #expect(summary.contains("secret-value") == false)
    #expect(summary.contains("clientvalue123") == false)
    #expect(summary.contains("session") == false)
    #expect(cookieSummary.contains("session2") == false)
    #expect(cookieSummary.contains("secret2") == false)
    #expect(summary.contains("<redacted>"))
    #expect(cookieSummary.contains("<redacted>"))
  }

  @Test
  func decodersFallbackForUnknownEnumValues() throws {
    let endpoint = try JSONDecoder().decode(
      LocalPortEndpoint.self,
      from: #"{"bindAddress":"localhost","addressFamily":"future_family","scope":"future_scope"}"#
        .data(using: .utf8)!
    )
    let metadata = try JSONDecoder().decode(
      LocalPortProcessMetadata.self,
      from: #"{"quality":"future_quality"}"#.data(using: .utf8)!
    )
    let listener = try JSONDecoder().decode(
      LocalPortListener.self,
      from: #"{"transport":"udp","port":3000}"#.data(using: .utf8)!
    )
    let snapshot = try JSONDecoder().decode(
      LocalPortSnapshot.self,
      from: #"{"status":"future_status"}"#.data(using: .utf8)!
    )
    let request = try JSONDecoder().decode(
      LocalPortRefreshRequest.self,
      from: #"{"requestID":{"rawValue":"req"},"refreshGeneration":1,"reason":"future_reason"}"#
        .data(using: .utf8)!
    )
    let remoteContext = try JSONDecoder().decode(
      LocalPortRemoteContextState.self,
      from: #"{"connectionState":"future_connection","capabilityState":"future_capability"}"#
        .data(using: .utf8)!
    )

    #expect(endpoint.addressFamily == .unknown)
    #expect(endpoint.scope == .unknown)
    #expect(metadata.quality == .unavailable)
    #expect(listener.transport == .tcp)
    #expect(snapshot.status == .idle)
    #expect(request.reason == .manual)
    #expect(remoteContext.connectionState == .idle)
    #expect(remoteContext.capabilityState == .notStarted)
  }

  @Test
  func refreshRequestKeepsSSHRemoteContextAnnotationOnly() throws {
    let requestedAt = Date(timeIntervalSince1970: 1_780_000_100)
    let context = LocalPortRequestContext(
      workspaceID: WorkspaceID("workspace-1"),
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: PaneContentID("pane-1"),
      localCWD: nil,
      remoteContextState: LocalPortRemoteContextState(
        requestedRemoteCWD: RemoteLocation(
          authority: "prod-web",
          path: "/srv/app",
          trust: .requested
        ),
        reportedRemoteCWD: RemoteLocation(
          authority: "prod-web",
          path: "/srv/app/current",
          trust: .reported
        ),
        connectionState: .connected,
        capabilityState: .unavailable
      )
    )
    let request = LocalPortRefreshRequest(
      requestID: LocalPortRequestID("request-1"),
      refreshGeneration: 2,
      requestedAt: requestedAt,
      reason: .contextChanged,
      context: context
    )

    #expect(request.requestedAt == requestedAt)
    #expect(request.context.workspaceID == WorkspaceID("workspace-1"))
    #expect(request.context.workspaceTabID == WorkspaceTabID("tab-1"))
    #expect(request.context.paneContentID == PaneContentID("pane-1"))
    #expect(request.context.localScanRoot == nil)
    #expect(request.context.remoteContextState?.effectiveRemoteCWD?.path == "/srv/app/current")
    #expect(request.reason.rawValue == "context_changed")

    let decoded = try JSONDecoder().decode(
      LocalPortRefreshRequest.self,
      from: try JSONEncoder().encode(request)
    )
    #expect(decoded == request)

    let legacy = try JSONDecoder().decode(
      LocalPortRefreshRequest.self,
      from: """
        {
          "requestID": { "rawValue": "legacy-request" },
          "refreshGeneration": 1
        }
        """.data(using: .utf8)!
    )
    #expect(legacy.requestedAt == Date(timeIntervalSince1970: 0))
    #expect(legacy.reason == .manual)
    #expect(legacy.context == LocalPortRequestContext())
  }

  @Test
  func requestContextAcceptsOnlyAbsoluteControlFreeLocalCWDAsScanRoot() throws {
    let valid = LocalPortRequestContext(localCWD: "  /Users/asyl/project  ")

    #expect(valid.localCWD == "/Users/asyl/project")
    #expect(valid.localScanRoot == "/Users/asyl/project")

    let relative = LocalPortRequestContext(localCWD: "project")
    let controlCharacter = LocalPortRequestContext(localCWD: "/Users/asyl/\u{0007}project")

    #expect(relative.localCWD == nil)
    #expect(relative.localScanRoot == nil)
    #expect(controlCharacter.localCWD == nil)
    #expect(controlCharacter.localScanRoot == nil)

    let decoded = try JSONDecoder().decode(
      LocalPortRequestContext.self,
      from: #"{"localCWD":"relative/project"}"#.data(using: .utf8)!
    )

    #expect(decoded.localCWD == nil)
    #expect(decoded.localScanRoot == nil)
  }

  @Test
  func endpointCarriesBindAddressAddressFamilyAndScopeFacts() throws {
    let endpoint = LocalPortEndpoint(
      bindAddress: "  ::1  ",
      addressFamily: .ipv6,
      scope: .loopback
    )

    #expect(endpoint.bindAddress == "::1")
    #expect(endpoint.address == "::1")
    #expect(endpoint.addressFamily == .ipv6)
    #expect(endpoint.scope == .loopback)
    #expect(endpoint.identityComponent == "loopback:ipv6:::1")

    let decoded = try JSONDecoder().decode(
      LocalPortEndpoint.self,
      from: #"{"bindAddress":"127.0.0.1","addressFamily":"ipv4","scope":"loopback"}"#
        .data(using: .utf8)!
    )

    #expect(decoded.bindAddress == "127.0.0.1")
    #expect(decoded.addressFamily == .ipv4)

    let legacy = try JSONDecoder().decode(
      LocalPortEndpoint.self,
      from: #"{"address":"0.0.0.0","scope":"wildcard"}"#.data(using: .utf8)!
    )

    #expect(legacy.bindAddress == "0.0.0.0")
    #expect(legacy.address == "0.0.0.0")
    #expect(legacy.addressFamily == .unknown)
    #expect(legacy.scope == .wildcard)
  }
}
