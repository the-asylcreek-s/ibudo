/// The connection state the server writes on an SSH pane row, beside `serverResource`.
public struct SSHConnectionRowState: Sendable, Codable, Equatable {
  public var state: ServerSSHConnectionSnapshot.State
  public var exitCode: Int?
  public var error: String?

  public init(state: ServerSSHConnectionSnapshot.State, exitCode: Int? = nil, error: String? = nil) {
    self.state = state
    self.exitCode = exitCode
    self.error = error
  }

  public var processState: SSHProcessState { state.processState }
  public var exitedCleanly: Bool { state == .disconnected && exitCode == 0 }
}

public struct SSHTerminalPaneContext: Sendable, Codable, Equatable {
  public var startupProgress: SSHStartupProgress? = nil
  /// The connection and its state belong to the server: it writes both on the row, and an app
  /// only reads them. Neither is ever encoded back.
  public var serverResource: ServerSSHConnectionResource?
  public var connection: SSHConnectionRowState?
  public var launchIdentity: SSHPaneLaunchIdentity
  public var resolvedDisplayLabel: String
  public var requestedRemoteCWD: RemoteLocation? {
    didSet {
      requestedRemoteCWD = Self.requestedLocation(requestedRemoteCWD)
    }
  }
  public var reportedRemoteCWD: RemoteLocation?
  /// The kernel directory of the shell in front while it is not the reporting shell. Live only,
  /// never encoded.
  public var fallbackRemoteCWD: RemoteLocation?
  public var remoteConnectionGeneration: SSHCapabilityConnectionGeneration?
  public private(set) var remoteCapabilitySessionID: String?
  public var remoteCapabilityState: SSHRemoteCapabilityState
  public var remoteCapabilityDiagnostic: SSHRemoteCapabilityDiagnostic?
  public var remoteCapabilitySummary: SSHRemoteCapabilitySessionSummary?
  public var processState: SSHProcessState
  public var titleMetadata: TerminalTitleMetadata
  public var startupIntent: SSHStartupIntent

  public init(
    launchIdentity: SSHPaneLaunchIdentity,
    resolvedDisplayLabel: String? = nil,
    requestedRemoteCWD: RemoteLocation? = nil,
    reportedRemoteCWD: RemoteLocation? = nil,
    remoteCapabilitySessionID: String? = nil,
    remoteCapabilityState: SSHRemoteCapabilityState = .notStarted,
    remoteCapabilityDiagnostic: SSHRemoteCapabilityDiagnostic? = nil,
    remoteCapabilitySummary: SSHRemoteCapabilitySessionSummary? = nil,
    processState: SSHProcessState = .notStarted,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    startupIntent: SSHStartupIntent = .sshSession,
    serverResource: ServerSSHConnectionResource? = nil,
    connection: SSHConnectionRowState? = nil
  ) {
    self.serverResource = serverResource
    self.connection = connection
    self.launchIdentity = launchIdentity
    self.resolvedDisplayLabel = resolvedDisplayLabel ?? launchIdentity.displayLabel
    self.requestedRemoteCWD = Self.requestedLocation(requestedRemoteCWD)
    self.reportedRemoteCWD = reportedRemoteCWD
    self.remoteCapabilitySessionID =
      SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(remoteCapabilitySessionID)
    self.remoteCapabilityState = remoteCapabilityState
    self.remoteCapabilityDiagnostic = remoteCapabilityDiagnostic
    self.remoteCapabilitySummary = remoteCapabilitySummary
    self.processState = processState
    self.titleMetadata = titleMetadata
    self.startupIntent = startupIntent
  }

  public mutating func updateRemoteCapabilitySessionID(_ sessionID: String?) {
    remoteCapabilitySessionID =
      SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(sessionID)
  }

  private enum CodingKeys: String, CodingKey {
    case launchIdentity
    case serverResource
    case connection
    case resolvedDisplayLabel
    case requestedRemoteCWD
    case reportedRemoteCWD
    case processState
    case titleMetadata
    case startupIntent
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let launchIdentity = try container.decode(SSHPaneLaunchIdentity.self, forKey: .launchIdentity)

    self.serverResource = try container.decodeIfPresent(
      ServerSSHConnectionResource.self, forKey: .serverResource)
    self.connection = try container.decodeIfPresent(
      SSHConnectionRowState.self, forKey: .connection)
    self.launchIdentity = launchIdentity
    self.resolvedDisplayLabel =
      try container.decodeIfPresent(String.self, forKey: .resolvedDisplayLabel)
      ?? launchIdentity.displayLabel
    self.requestedRemoteCWD = Self.requestedLocation(
      try container.decodeIfPresent(RemoteLocation.self, forKey: .requestedRemoteCWD)
    )
    _ = try container.decodeIfPresent(RemoteLocation.self, forKey: .reportedRemoteCWD)
    self.reportedRemoteCWD = nil
    self.remoteConnectionGeneration = nil
    self.remoteCapabilitySessionID = nil
    self.remoteCapabilityState = .notStarted
    self.remoteCapabilityDiagnostic = nil
    self.remoteCapabilitySummary = nil
    self.processState =
      (try? container.decodeIfPresent(SSHProcessState.self, forKey: .processState)) ?? .notStarted
    self.titleMetadata =
      try container.decodeIfPresent(TerminalTitleMetadata.self, forKey: .titleMetadata)
      ?? TerminalTitleMetadata()
    self.startupIntent =
      try container.decodeIfPresent(SSHStartupIntent.self, forKey: .startupIntent) ?? .sshSession
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(launchIdentity, forKey: .launchIdentity)
    try container.encode(resolvedDisplayLabel, forKey: .resolvedDisplayLabel)
    try container.encodeIfPresent(
      Self.requestedLocation(requestedRemoteCWD),
      forKey: .requestedRemoteCWD
    )
    try container.encode(processState, forKey: .processState)
    try container.encode(titleMetadata, forKey: .titleMetadata)
    try container.encode(startupIntent, forKey: .startupIntent)
  }

  /// Reconnect applies to a pane with no connection resource, and to one whose connection is down
  /// and did not end cleanly.
  public var canReconnect: Bool {
    guard serverResource != nil else { return true }
    return connection.map { $0.state.isDown && !$0.exitedCleanly } ?? true
  }

  /// The connection is down or coming back, so what was read through it stays on screen. The row's
  /// connection state is not compared: it can lag the drop that cleared the reported folder, and in
  /// an outage the helper gives up before ssh does.
  public var holdsRemoteContent: Bool {
    serverResource != nil && connection?.exitedCleanly == false && trustedReportedRemoteCWD == nil
  }

  /// The connection is up and this pane's viewer is only attaching to it, as when another Mac's
  /// workspace is shown again.
  public var awaitsFolderReport: Bool {
    connection?.state == .connected && [.notStarted, .ended].contains(remoteCapabilityState)
  }

  public var effectiveRemoteCWD: RemoteLocation? {
    trustedReportedRemoteCWD ?? Self.requestedLocation(requestedRemoteCWD)
  }

  /// The directory the pane is in, as the helper vouches for it. The helper only sets the fallback
  /// while a shell that reports nothing is in front, so it wins over the last report.
  public var trustedReportedRemoteCWD: RemoteLocation? {
    if let fallback = fallbackRemoteCWD, fallback.trust == .reported { return fallback }
    guard reportedRemoteCWD?.trust == .reported else { return nil }
    return reportedRemoteCWD
  }

  private static func requestedLocation(_ location: RemoteLocation?) -> RemoteLocation? {
    guard location?.trust == .requested else { return nil }
    return location
  }
}

public struct RemoteLocation: Sendable, Codable, Equatable {
  public var scheme: RemoteLocationScheme
  public var authority: String
  public var path: String?
  public var trust: RemoteLocationTrust

  public init(
    scheme: RemoteLocationScheme = .ssh,
    authority: String,
    path: String? = nil,
    trust: RemoteLocationTrust
  ) {
    self.scheme = scheme
    self.authority = authority
    self.path = path
    self.trust = trust
  }

  private enum CodingKeys: String, CodingKey {
    case scheme
    case authority
    case path
    case trust
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.scheme =
      try container.decodeIfPresent(RemoteLocationScheme.self, forKey: .scheme) ?? .ssh
    self.authority = try container.decode(String.self, forKey: .authority)
    self.path = try container.decodeIfPresent(String.self, forKey: .path)
    self.trust = try container.decode(RemoteLocationTrust.self, forKey: .trust)
  }
}

public enum RemoteLocationScheme: String, Sendable, Codable, Equatable {
  case ssh
}

public enum RemoteLocationTrust: String, Sendable, Codable, Equatable {
  case untrusted
  case requested
  case reported
}

public enum SSHStartupIntent: String, Sendable, Codable, Equatable {
  case sshSession = "ssh_session"
}
