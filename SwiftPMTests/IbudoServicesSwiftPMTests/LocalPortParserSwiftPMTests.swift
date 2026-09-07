import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("LocalPortParserSwiftPMTests")
struct LocalPortParserSwiftPMTests {
  @Test
  func lsofFileTypePreservesWildcardFamilyForPanelURLs() throws {
    let listeners = try Self.parseLsof(records: [
      "p100", "cServer", "f3", "tIPv6", "n*:3000",
      "f4", "tIPv4", "n*:3001",
      "f5", "n*:3002",
      "p101", "cOther", "n*:3003",
    ])
    #expect(
      listeners.map { $0.endpoints.first?.addressFamily } == [.ipv6, .ipv4, .unknown, .unknown])
    #expect(LocalPortURLPolicy.url(for: listeners[0])?.absoluteString == "http://[::1]:3000")
    #expect(LocalPortURLPolicy.url(for: listeners[1])?.absoluteString == "http://127.0.0.1:3001")
  }

  @Test
  func lsofFixtureParsesAcceptedEndpointExamples() throws {
    let listeners = try Self.parseLsof(
      records: [
        "p101", "cVite", "n*:5173",
        "p102", "cLoopback", "n127.0.0.1:5174",
        "p103", "cIPv6", "n[::1]:5175",
        "p104", "cHost", "nlocalhost:5176",
        "p105", "cLAN", "n192.168.1.10:5177",
      ]
    )

    #expect(listeners.map(\.port) == [5173, 5174, 5175, 5176, 5177])
    #expect(listeners[0].endpoints == [
      LocalPortEndpoint(bindAddress: "*", addressFamily: .unknown, scope: .wildcard)
    ])
    #expect(listeners[1].endpoints == [
      LocalPortEndpoint(bindAddress: "127.0.0.1", addressFamily: .ipv4, scope: .loopback)
    ])
    #expect(listeners[2].endpoints == [
      LocalPortEndpoint(bindAddress: "::1", addressFamily: .ipv6, scope: .loopback)
    ])
    #expect(listeners[3].endpoints == [
      LocalPortEndpoint(bindAddress: "localhost", addressFamily: .hostname, scope: .loopback)
    ])
    #expect(listeners[4].endpoints == [
      LocalPortEndpoint(bindAddress: "192.168.1.10", addressFamily: .ipv4, scope: .interface)
    ])
  }

  @Test
  func lsofFixtureIgnoresMalformedRowsAndUnsupportedRecordsWithoutLosingContext() throws {
    let listeners = try Self.parseLsof(
      records: [
        "p201",
        "cServer",
        "ftxt",
        "nnot-an-endpoint",
        "f10",
        "n127.0.0.1:8080",
      ]
    )

    #expect(listeners.count == 1)
    #expect(listeners[0].port == 8080)
    #expect(listeners[0].process.pid == 201)
    #expect(listeners[0].process.lsofCommandName == "Server")
  }

  @Test
  func lsofFixtureGroupsRepeatedRowsForSameLogicalListener() throws {
    let listeners = try Self.parseLsof(
      records: [
        "p301", "cNode", "n127.0.0.1:3000",
        "p301", "cNode", "n127.0.0.1:3000",
        "p301", "cNode", "n[::1]:3000",
      ]
    )

    #expect(listeners.count == 1)
    #expect(listeners[0].port == 3000)
    #expect(listeners[0].endpoints == [
      LocalPortEndpoint(bindAddress: "127.0.0.1", addressFamily: .ipv4, scope: .loopback),
      LocalPortEndpoint(bindAddress: "::1", addressFamily: .ipv6, scope: .loopback),
    ])
  }

  @Test
  func lsofFixtureRejectsInvalidPortsAndHumanColumnOutput() throws {
    let listeners = try Self.parseLsof(
      records: [
        "p401", "cBad", "n127.0.0.1",
        "n127.0.0.1:0",
        "n127.0.0.1:-1",
        "n127.0.0.1:65536",
        "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME",
        "node 401 user 10u IPv4 0 TCP localhost:5173 (LISTEN)",
        "nlocalhost:5173",
      ]
    )

    #expect(listeners.count == 1)
    #expect(listeners[0].port == 5173)
    #expect(listeners[0].process.pid == 401)
  }

  @Test
  func lsofFixtureReturnsParseFailedWhenAllEndpointRowsAreMalformed() {
    let result = LocalPortLsofParser.parse(
      Self.data(
        [
          "p402", "cBroken", "nnot-an-endpoint", "n127.0.0.1:0", "n127.0.0.1:65536",
        ].joined(separator: "\n")
      )
    )

    guard case .failure(let error) = result else {
      Issue.record("Expected parser failure for non-empty lsof output with no valid endpoints.")
      return
    }
    #expect(error.message == "lsof output did not contain valid listener endpoints.")
  }

  @Test
  func lsofFixtureParsesNulDelimitedMachineRecords() throws {
    let listeners = try Self.parseLsof(
      data: Data(["p403", "cNulServer", "n127.0.0.1:4030"].joined(separator: "\0").utf8)
    )

    #expect(listeners.count == 1)
    #expect(listeners[0].port == 4030)
    #expect(listeners[0].process.pid == 403)
    #expect(listeners[0].process.lsofCommandName == "NulServer")
  }

  @Test
  func lsofFixtureSortsDeterministically() throws {
    let listeners = try Self.parseLsof(
      records: [
        "p9", "cZulu", "n[::1]:9000",
        "p8", "cAlpha", "n127.0.0.1:9000",
        "p7", "cBeta", "n*:8000",
      ]
    )

    #expect(listeners.map { "\($0.port):\($0.process.lsofCommandName ?? ""):\($0.process.pid ?? 0)" } == [
      "8000:Beta:7",
      "9000:Alpha:8",
      "9000:Zulu:9",
    ])
  }

  @Test
  func psFixtureEnrichesProcessMetadata() throws {
    let listeners = try Self.parseLsof(records: ["p501", "cnode", "n127.0.0.1:5010"])
    let enrichment = LocalPortMetadataEnricher.enrich(
      listeners,
      psOutput: Self.data(
        """
          501 /usr/local/bin/node /usr/local/bin/node server.js --port 5010
        """
      )
    )

    #expect(enrichment.listeners.count == 1)
    #expect(enrichment.listeners[0].process.pid == 501)
    #expect(enrichment.listeners[0].process.lsofCommandName == "node")
    #expect(enrichment.listeners[0].process.executableLabel == "node")
    #expect(enrichment.listeners[0].process.commandSummary == "/usr/local/bin/node server.js --port 5010")
    #expect(enrichment.listeners[0].process.quality == .complete)
    #expect(enrichment.diagnostics.isEmpty)
  }

  @Test
  func psFailureIsPartialMetadataNotListenerFailure() throws {
    let listeners = try Self.parseLsof(records: ["p601", "cPreview", "nlocalhost:6010"])
    let enrichment = LocalPortMetadataEnricher.enrich(
      listeners,
      psOutput: nil,
      psFailureMessage: "ps exited 1"
    )

    #expect(enrichment.listeners.count == 1)
    #expect(enrichment.listeners[0].process.pid == 601)
    #expect(enrichment.listeners[0].process.quality == .partial)
    #expect(enrichment.diagnostics == [
      LocalPortDiagnostic(code: .portsMetadataPartial, message: "ps exited 1")
    ])
  }

  @Test
  func psFailurePreservesUnavailableMetadataWhenLsofHadNoProcessContext() throws {
    let listeners = try Self.parseLsof(records: ["n*:6020"])
    let enrichment = LocalPortMetadataEnricher.enrich(
      listeners,
      psOutput: nil,
      psFailureMessage: "ps exited 1"
    )

    #expect(enrichment.listeners.count == 1)
    #expect(enrichment.listeners[0].process.pid == nil)
    #expect(enrichment.listeners[0].process.lsofCommandName == nil)
    #expect(enrichment.listeners[0].process.quality == .unavailable)
    #expect(enrichment.diagnostics == [
      LocalPortDiagnostic(code: .portsMetadataPartial, message: "ps exited 1")
    ])
  }

  @Test
  func psFailureDiagnosticIsRedacted() throws {
    let listeners = try Self.parseLsof(records: ["p602", "cPreview", "nlocalhost:6020"])
    let enrichment = LocalPortMetadataEnricher.enrich(
      listeners,
      psOutput: nil,
      psFailureMessage: "ps failed for command --token secret-token"
    )

    #expect(enrichment.diagnostics == [
      LocalPortDiagnostic(code: .portsMetadataPartial, message: "ps failed for command --token <redacted>")
    ])
  }

  @Test
  func psCommandSummariesAreRedactedAndTruncated() throws {
    let listeners = try Self.parseLsof(records: ["p701", "cRails", "n127.0.0.1:7010"])
    let secret = String(repeating: "x", count: 220)
    let longTail = String(repeating: "tail", count: 80)
    let enrichment = LocalPortMetadataEnricher.enrich(
      listeners,
      psOutput: Self.data(
        """
          701 /usr/bin/ruby ruby server.rb --token \(secret) password=hunter2 Authorization: Bearer abc123 \(longTail)
        """
      )
    )

    let summary = try #require(enrichment.listeners[0].process.commandSummary)
    #expect(summary.count == LocalPortContractLimits.maxStringLength)
    #expect(!summary.contains(secret))
    #expect(!summary.contains("hunter2"))
    #expect(!summary.contains("abc123"))
    #expect(summary.contains("<redacted>"))
  }

  private static func parseLsof(records: [String]) throws -> [LocalPortListener] {
    try parseLsof(data: Data(records.joined(separator: "\n").utf8))
  }

  private static func parseLsof(data: Data) throws -> [LocalPortListener] {
    switch LocalPortLsofParser.parse(data) {
    case .success(let listeners):
      return listeners
    case .failure(let error):
      throw error
    }
  }

  private static func data(_ string: String) -> Data {
    Data(string.utf8)
  }
}
