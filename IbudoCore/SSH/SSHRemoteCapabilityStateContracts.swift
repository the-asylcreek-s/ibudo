public enum SSHRemoteCapabilityState: String, Sendable, Codable, Equatable, CaseIterable {
  case notStarted = "not_started"
  case evaluating
  case probing
  case bootstrapping
  case startingHelper = "starting_helper"
  case ready
  case unavailable
  case degraded
  case ended
}

public enum SSHRemoteCapabilityDiagnostic: String, Sendable, Codable, Equatable,
  CaseIterable
{
  case unsupportedPlatform = "unsupported_platform"
  case invalidLocalManifest = "invalid_local_manifest"
  case localProcessLaunchFailure = "local_process_launch_failure"
  case protocolMismatch = "protocol_mismatch"
  case malformedFrame = "malformed_frame"
  case deadline
  case cancellation
  case staleGeneration = "stale_generation"
  case preHandshakeUnavailable = "pre_handshake_unavailable"
}

public enum SSHRemoteCapabilityProtocolCategory: String, Sendable, Codable, Equatable {
  case version1 = "version_1"
}

public enum SSHRemoteHelperVersionCategory: String, Sendable, Codable, Equatable {
  case bundledCompatible = "bundled_compatible"
}

public struct SSHRemoteCapabilitySessionSummary: Sendable, Codable, Equatable {
  public let protocolCategory: SSHRemoteCapabilityProtocolCategory
  public let helperVersionCategory: SSHRemoteHelperVersionCategory
  public let capabilities: [SSHRemoteHelperCapability]

  public init(
    protocolCategory: SSHRemoteCapabilityProtocolCategory,
    helperVersionCategory: SSHRemoteHelperVersionCategory,
    capabilities: [SSHRemoteHelperCapability]
  ) throws {
    let requiredCapabilities: Set<SSHRemoteHelperCapability> = [.control, .filesystemTransport]
    guard !capabilities.isEmpty,
      capabilities.count <= SSHRemoteHelperCapability.allCases.count,
      Set(capabilities).count == capabilities.count,
      requiredCapabilities.isSubset(of: Set(capabilities))
    else {
      throw SSHRemoteCapabilitySummaryError.invalidCapabilities
    }
    self.protocolCategory = protocolCategory
    self.helperVersionCategory = helperVersionCategory
    self.capabilities = capabilities
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      protocolCategory: container.decode(
        SSHRemoteCapabilityProtocolCategory.self,
        forKey: .protocolCategory
      ),
      helperVersionCategory: container.decode(
        SSHRemoteHelperVersionCategory.self,
        forKey: .helperVersionCategory
      ),
      capabilities: container.decode([SSHRemoteHelperCapability].self, forKey: .capabilities)
    )
  }
}

public enum SSHRemoteCapabilitySummaryError: Error, Sendable, Equatable {
  case invalidCapabilities
}

public enum SSHRemoteCapabilityProjectionLimits {
  public static let maximumSessionIdentifierBytes = 256

  public static func validatedSessionIdentifier(_ value: String?) -> String? {
    guard let value, !value.isEmpty,
      value.utf8.count <= maximumSessionIdentifierBytes,
      value.allSatisfy({ character in
        character.isASCII
          && (character.isLetter || character.isNumber || "._-".contains(character))
      })
    else {
      return nil
    }
    return value
  }
}

public struct SSHRemoteCapabilitySnapshot: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let generation: SSHCapabilityConnectionGeneration
  public let sessionID: String?
  public let state: SSHRemoteCapabilityState
  public let diagnostic: SSHRemoteCapabilityDiagnostic?
  public let summary: SSHRemoteCapabilitySessionSummary?

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    self.init(
      paneContentID: paneContentID,
      generation: generation,
      sessionID: nil,
      state: .notStarted,
      diagnostic: nil,
      summary: nil
    )
  }

  public init(
    ownerHelper: ServerSSHHelperSnapshot?, paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let capabilities = Array(
      Set((ownerHelper?.capabilities ?? []).compactMap(SSHRemoteHelperCapability.init(rawValue:))))
    let summary = try? SSHRemoteCapabilitySessionSummary(
      protocolCategory: .version1, helperVersionCategory: .bundledCompatible,
      capabilities: capabilities.sorted { $0.rawValue < $1.rawValue })
    let state: SSHRemoteCapabilityState
    switch ownerHelper?.state {
    case "ready": state = summary == nil ? .unavailable : .ready
    case "bootstrapping": state = .bootstrapping
    case nil: state = .notStarted
    default: state = .unavailable
    }
    self.init(
      paneContentID: paneContentID, generation: generation,
      sessionID: ownerHelper?.sessionID, state: state,
      diagnostic: state == .unavailable ? .preHandshakeUnavailable : nil,
      summary: state == .ready ? summary : nil)
  }

  fileprivate init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    sessionID: String?,
    state: SSHRemoteCapabilityState,
    diagnostic: SSHRemoteCapabilityDiagnostic?,
    summary: SSHRemoteCapabilitySessionSummary?
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
    self.sessionID = SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(sessionID)
    self.state = state
    self.diagnostic = diagnostic
    self.summary = summary
  }
}

public enum SSHRemoteCapabilityEvent: Sendable, Equatable {
  case evaluationStarted(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  )
  case probeStarted(paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration)
  case bootstrapStarted(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  )
  case helperStartBegan(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  )
  case becameReady(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    sessionID: String,
    summary: SSHRemoteCapabilitySessionSummary
  )
  case failedBeforeReady(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    diagnostic: SSHRemoteCapabilityDiagnostic
  )
  case requiredTransportFailed(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    diagnostic: SSHRemoteCapabilityDiagnostic
  )
  case owningEnded(paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration)

  fileprivate var identity: SSHCapabilityEventIdentity {
    switch self {
    case .evaluationStarted(let paneContentID, let generation),
      .probeStarted(let paneContentID, let generation),
      .bootstrapStarted(let paneContentID, let generation),
      .helperStartBegan(let paneContentID, let generation),
      .becameReady(let paneContentID, let generation, _, _),
      .failedBeforeReady(let paneContentID, let generation, _),
      .requiredTransportFailed(let paneContentID, let generation, _),
      .owningEnded(let paneContentID, let generation):
      return SSHCapabilityEventIdentity(paneContentID: paneContentID, generation: generation)
    }
  }
}

public enum SSHRemoteCapabilityReducer {
  public static func reduce(
    _ snapshot: SSHRemoteCapabilitySnapshot,
    event: SSHRemoteCapabilityEvent
  ) -> SSHRemoteCapabilitySnapshot? {
    guard event.identity.paneContentID == snapshot.paneContentID,
      event.identity.generation == snapshot.generation,
      snapshot.state != .ended
    else {
      return nil
    }

    let state: SSHRemoteCapabilityState
    let diagnostic: SSHRemoteCapabilityDiagnostic?
    let summary: SSHRemoteCapabilitySessionSummary?
    var sessionID = snapshot.sessionID
    switch (snapshot.state, event) {
    case (.notStarted, .evaluationStarted):
      (state, diagnostic, summary, sessionID) = (.evaluating, nil, nil, nil)
    case (.evaluating, .probeStarted):
      (state, diagnostic, summary, sessionID) = (.probing, nil, nil, nil)
    case (.probing, .bootstrapStarted):
      (state, diagnostic, summary, sessionID) = (.bootstrapping, nil, nil, nil)
    case (.bootstrapping, .helperStartBegan):
      (state, diagnostic, summary, sessionID) = (.startingHelper, nil, nil, nil)
    case (.startingHelper, .becameReady(_, _, let readySessionID, let readySummary)):
      guard
        let validatedSessionID = SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(
          readySessionID)
      else { return nil }
      sessionID = validatedSessionID
      (state, diagnostic, summary) = (.ready, nil, readySummary)
    case (.evaluating, .failedBeforeReady(_, _, let code)),
      (.probing, .failedBeforeReady(_, _, let code)),
      (.bootstrapping, .failedBeforeReady(_, _, let code)),
      (.startingHelper, .failedBeforeReady(_, _, let code)):
      (state, diagnostic, summary, sessionID) = (.unavailable, code, nil, nil)
    case (.ready, .requiredTransportFailed(_, _, let code)):
      (state, diagnostic, summary) = (.degraded, code, snapshot.summary)
    case (_, .owningEnded):
      (state, diagnostic, summary, sessionID) = (.ended, nil, nil, nil)
    default:
      return nil
    }

    return SSHRemoteCapabilitySnapshot(
      paneContentID: snapshot.paneContentID,
      generation: snapshot.generation,
      sessionID: sessionID,
      state: state,
      diagnostic: diagnostic,
      summary: summary
    )
  }
}
