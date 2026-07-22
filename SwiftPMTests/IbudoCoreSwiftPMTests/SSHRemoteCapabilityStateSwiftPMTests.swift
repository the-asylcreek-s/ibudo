import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteCapabilityStateSwiftPMTests")
struct SSHRemoteCapabilityStateSwiftPMTests {
  @Test
  func stateContainsExactlyTheNineContractStates() {
    #expect(
      SSHRemoteCapabilityState.allCases == [
        .notStarted, .evaluating, .probing, .bootstrapping, .startingHelper,
        .ready, .unavailable, .degraded, .ended,
      ])
  }

  @Test
  func reducerAllowsTheReadyPathAndPostReadyDegradation() throws {
    let paneID: PaneContentID = "pane-1"
    let generation = SSHCapabilityConnectionGeneration()
    var snapshot = SSHRemoteCapabilitySnapshot(paneContentID: paneID, generation: generation)

    for event in [
      SSHRemoteCapabilityEvent.evaluationStarted(paneContentID: paneID, generation: generation),
      .probeStarted(paneContentID: paneID, generation: generation),
      .bootstrapStarted(paneContentID: paneID, generation: generation),
      .helperStartBegan(paneContentID: paneID, generation: generation),
      .becameReady(
        paneContentID: paneID,
        generation: generation,
        sessionID: "session-1",
        summary: try SSHRemoteCapabilitySessionSummary(
          protocolCategory: .version1,
          helperVersionCategory: .bundledCompatible,
          capabilities: [.control, .filesystemTransport]
        )
      ),
    ] {
      snapshot = try #require(SSHRemoteCapabilityReducer.reduce(snapshot, event: event))
    }
    #expect(snapshot.state == .ready)
    #expect(snapshot.sessionID == "session-1")
    #expect(snapshot.summary?.capabilities == [.control, .filesystemTransport])

    snapshot = try #require(
      SSHRemoteCapabilityReducer.reduce(
        snapshot,
        event: .requiredTransportFailed(
          paneContentID: paneID,
          generation: generation,
          diagnostic: .malformedFrame
        )
      ))
    #expect(snapshot.state == .degraded)
    #expect(snapshot.sessionID == "session-1")
    #expect(snapshot.diagnostic == .malformedFrame)
  }

  @Test
  func preReadyFailureIsUnavailableAndEveryOwningEndIsTerminal() throws {
    let paneID: PaneContentID = "pane-1"
    let generation = SSHCapabilityConnectionGeneration()
    let initial = SSHRemoteCapabilitySnapshot(paneContentID: paneID, generation: generation)
    let evaluating = try #require(
      SSHRemoteCapabilityReducer.reduce(
        initial,
        event: .evaluationStarted(paneContentID: paneID, generation: generation)
      ))
    let unavailable = try #require(
      SSHRemoteCapabilityReducer.reduce(
        evaluating,
        event: .failedBeforeReady(
          paneContentID: paneID,
          generation: generation,
          diagnostic: .unsupportedPlatform
        )
      ))
    #expect(unavailable.state == .unavailable)
    #expect(unavailable.sessionID == nil)

    let ended = try #require(
      SSHRemoteCapabilityReducer.reduce(
        unavailable,
        event: .owningEnded(paneContentID: paneID, generation: generation)
      ))
    #expect(ended.state == .ended)
    #expect(ended.sessionID == nil)
    #expect(
      SSHRemoteCapabilityReducer.reduce(
        ended,
        event: .owningEnded(paneContentID: paneID, generation: generation)
      ) == nil)
  }

  @Test
  func reducerRejectsWrongPaneStaleGenerationAndInvalidFailureClass() throws {
    let generation = SSHCapabilityConnectionGeneration()
    let snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: "pane-1",
      generation: generation
    )

    #expect(
      SSHRemoteCapabilityReducer.reduce(
        snapshot,
        event: .evaluationStarted(paneContentID: "pane-2", generation: generation)
      ) == nil)
    #expect(
      SSHRemoteCapabilityReducer.reduce(
        snapshot,
        event: .evaluationStarted(
          paneContentID: "pane-1",
          generation: SSHCapabilityConnectionGeneration()
        )
      ) == nil)
    #expect(
      SSHRemoteCapabilityReducer.reduce(
        snapshot,
        event: .requiredTransportFailed(
          paneContentID: "pane-1",
          generation: generation,
          diagnostic: .protocolMismatch
        )
      ) == nil)
  }

  @Test
  func diagnosticsAreAnExactSafeAllowlist() {
    #expect(
      SSHRemoteCapabilityDiagnostic.allCases == [
        .unsupportedProxyConfiguration, .unsupportedMatchExec, .unsupportedDynamicInclude,
        .unsupportedDynamicMatch, .manualConfigDrift, .unsupportedPlatform, .invalidLocalManifest,
        .localProcessLaunchFailure,
        .protocolMismatch, .malformedFrame, .deadline, .cancellation, .staleGeneration,
        .preHandshakeUnavailable,
      ])
  }

  @Test
  func panePersistenceDropsLiveCapabilityProjection() throws {
    let context = SSHTerminalPaneContext(
      hostIntent: SSHHostIntent(rawHost: "prod"),
      remoteCapabilitySessionID: "must-not-persist",
      remoteCapabilityState: .ready,
      remoteCapabilityDiagnostic: .protocolMismatch,
      remoteCapabilitySummary: try SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1,
        helperVersionCategory: .bundledCompatible,
        capabilities: [.control, .filesystemTransport]
      )
    )
    let data = try JSONEncoder().encode(context)
    let json = String(decoding: data, as: UTF8.self)
    let decoded = try JSONDecoder().decode(SSHTerminalPaneContext.self, from: data)

    #expect(!json.contains("must-not-persist"))
    #expect(!json.contains("remoteCapability"))
    #expect(decoded.remoteCapabilitySessionID == nil)
    #expect(decoded.remoteCapabilityState == .notStarted)
    #expect(decoded.remoteCapabilityDiagnostic == nil)
    #expect(decoded.remoteCapabilitySummary == nil)
  }

  @Test
  func paneProjectionRejectsUnboundedSessionIdentifiersAndSummaries() throws {
    let invalidID = String(repeating: "a", count: 257)
    var context = SSHTerminalPaneContext(
      hostIntent: SSHHostIntent(rawHost: "prod"),
      remoteCapabilitySessionID: invalidID
    )
    #expect(context.remoteCapabilitySessionID == nil)
    context.updateRemoteCapabilitySessionID("bounded-session")
    #expect(context.remoteCapabilitySessionID == "bounded-session")
    context.updateRemoteCapabilitySessionID(invalidID)
    #expect(context.remoteCapabilitySessionID == nil)
    #expect(SSHRemoteCapabilityDiagnostic.manualConfigDrift.rawValue == "manual_config_drift")
    #expect(throws: SSHRemoteCapabilitySummaryError.self) {
      try SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1,
        helperVersionCategory: .bundledCompatible,
        capabilities: [.control, .control]
      )
    }
    #expect(throws: SSHRemoteCapabilitySummaryError.self) {
      try SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1,
        helperVersionCategory: .bundledCompatible,
        capabilities: [.control]
      )
    }
    let invalidSummary = """
      {
        "protocolCategory": "version_1",
        "helperVersionCategory": "bundled_compatible",
        "capabilities": ["control", "control"]
      }
      """.data(using: .utf8)!
    #expect(throws: SSHRemoteCapabilitySummaryError.self) {
      try JSONDecoder().decode(SSHRemoteCapabilitySessionSummary.self, from: invalidSummary)
    }
  }
}
