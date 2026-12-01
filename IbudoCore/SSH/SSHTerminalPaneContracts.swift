public struct SSHTerminalPaneContext: Sendable, Codable, Equatable {
  public enum ManagedBindingState: Sendable, Equatable {
    case awaiting, missing
  }

  public var managedBindingState: ManagedBindingState? = nil
  public var startupProgress: SSHStartupProgress? = nil
  public var pendingServerConnection: ServerSSHPendingConnection?
  public var serverResource: ServerSSHConnectionResource?
  public var closePending: Bool
  public var launchIdentity: SSHPaneLaunchIdentity
  public var resolvedDisplayLabel: String
  public var requestedRemoteCWD: RemoteLocation? {
    didSet {
      requestedRemoteCWD = Self.requestedLocation(requestedRemoteCWD)
    }
  }
  public var reportedRemoteCWD: RemoteLocation?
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
    pendingServerConnection: ServerSSHPendingConnection? = nil,
    closePending: Bool = false
  ) {
    self.pendingServerConnection = pendingServerConnection
    self.serverResource = serverResource
    self.closePending = closePending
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
    case pendingServerConnection
    case serverResource
    case closePending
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

    self.pendingServerConnection = try container.decodeIfPresent(
      ServerSSHPendingConnection.self, forKey: .pendingServerConnection)
    self.serverResource = try container.decodeIfPresent(
      ServerSSHConnectionResource.self, forKey: .serverResource)
    self.closePending = try container.decodeIfPresent(Bool.self, forKey: .closePending) ?? false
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
    try container.encodeIfPresent(serverResource, forKey: .serverResource)
    try container.encodeIfPresent(pendingServerConnection, forKey: .pendingServerConnection)
    if closePending { try container.encode(true, forKey: .closePending) }
    try container.encode(resolvedDisplayLabel, forKey: .resolvedDisplayLabel)
    try container.encodeIfPresent(
      Self.requestedLocation(requestedRemoteCWD),
      forKey: .requestedRemoteCWD
    )
    try container.encode(processState, forKey: .processState)
    try container.encode(titleMetadata, forKey: .titleMetadata)
    try container.encode(startupIntent, forKey: .startupIntent)
  }

  public var effectiveRemoteCWD: RemoteLocation? {
    trustedReportedRemoteCWD ?? Self.requestedLocation(requestedRemoteCWD)
  }

  public var trustedReportedRemoteCWD: RemoteLocation? {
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
