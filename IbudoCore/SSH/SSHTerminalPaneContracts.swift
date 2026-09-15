public struct SSHHostIntent: Sendable, Codable, Equatable {
  public var rawHost: String
  public var configAlias: String?
  public var requestedUser: String?
  public var requestedHost: String?
  public var requestedPort: Int?
  public var requestedOptions: [SSHOption]
  public var hostKeyPolicy: SSHHostKeyPolicy
  public var agentPolicy: SSHAgentPolicy

  public init(
    rawHost: String,
    configAlias: String? = nil,
    requestedUser: String? = nil,
    requestedHost: String? = nil,
    requestedPort: Int? = nil,
    requestedOptions: [SSHOption] = [],
    hostKeyPolicy: SSHHostKeyPolicy = .openSSHDefault,
    agentPolicy: SSHAgentPolicy = .openSSHDefault
  ) {
    self.rawHost = rawHost
    self.configAlias = configAlias
    self.requestedUser = requestedUser
    self.requestedHost = requestedHost
    self.requestedPort = requestedPort
    self.requestedOptions = requestedOptions
    self.hostKeyPolicy = hostKeyPolicy
    self.agentPolicy = agentPolicy
  }

  public var displayLabel: String {
    let trimmedHost = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmedHost.isEmpty ? rawHost : trimmedHost
  }

  private enum CodingKeys: String, CodingKey {
    case rawHost
    case configAlias
    case requestedUser
    case requestedHost
    case requestedPort
    case requestedOptions
    case hostKeyPolicy
    case agentPolicy
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.rawHost = try container.decode(String.self, forKey: .rawHost)
    self.configAlias = try container.decodeIfPresent(String.self, forKey: .configAlias)
    self.requestedUser = try container.decodeIfPresent(String.self, forKey: .requestedUser)
    self.requestedHost = try container.decodeIfPresent(String.self, forKey: .requestedHost)
    self.requestedPort = try container.decodeIfPresent(Int.self, forKey: .requestedPort)
    self.requestedOptions =
      try container.decodeIfPresent([SSHOption].self, forKey: .requestedOptions) ?? []
    self.hostKeyPolicy =
      try container.decodeIfPresent(SSHHostKeyPolicy.self, forKey: .hostKeyPolicy)
      ?? .openSSHDefault
    self.agentPolicy =
      try container.decodeIfPresent(SSHAgentPolicy.self, forKey: .agentPolicy)
      ?? .openSSHDefault
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(rawHost, forKey: .rawHost)
    try container.encodeIfPresent(configAlias, forKey: .configAlias)
    try container.encodeIfPresent(requestedUser, forKey: .requestedUser)
    try container.encodeIfPresent(requestedHost, forKey: .requestedHost)
    try container.encodeIfPresent(requestedPort, forKey: .requestedPort)
    if !requestedOptions.isEmpty {
      try container.encode(requestedOptions, forKey: .requestedOptions)
    }
    try container.encode(hostKeyPolicy, forKey: .hostKeyPolicy)
    try container.encode(agentPolicy, forKey: .agentPolicy)
  }
}

public struct SSHOption: Sendable, Codable, Equatable {
  public var key: String
  public var value: String?

  public init(key: String, value: String? = nil) {
    self.key = key
    self.value = value
  }

  public var argumentValue: String {
    guard let value else {
      return key
    }

    return "\(key)=\(value)"
  }
}

public enum SSHHostKeyPolicy: String, Sendable, Codable, Equatable {
  case openSSHDefault = "openssh_default"
}

public enum SSHAgentPolicy: String, Sendable, Codable, Equatable {
  case openSSHDefault = "openssh_default"
}

public struct SSHTerminalPaneContext: Sendable, Codable, Equatable {
  public var startupProgress: SSHStartupProgress? = nil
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
    startupIntent: SSHStartupIntent = .sshSession
  ) {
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

  public init(
    hostIntent: SSHHostIntent,
    resolvedDisplayLabel: String? = nil,
    requestedRemoteCWD: RemoteLocation? = nil,
    reportedRemoteCWD: RemoteLocation? = nil,
    remoteCapabilitySessionID: String? = nil,
    remoteCapabilityState: SSHRemoteCapabilityState = .notStarted,
    remoteCapabilityDiagnostic: SSHRemoteCapabilityDiagnostic? = nil,
    remoteCapabilitySummary: SSHRemoteCapabilitySessionSummary? = nil,
    processState: SSHProcessState = .notStarted,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    startupIntent: SSHStartupIntent = .sshSession
  ) {
    self.init(
      launchIdentity: .manual(hostIntent),
      resolvedDisplayLabel: resolvedDisplayLabel,
      requestedRemoteCWD: requestedRemoteCWD,
      reportedRemoteCWD: reportedRemoteCWD,
      remoteCapabilitySessionID: remoteCapabilitySessionID,
      remoteCapabilityState: remoteCapabilityState,
      remoteCapabilityDiagnostic: remoteCapabilityDiagnostic,
      remoteCapabilitySummary: remoteCapabilitySummary,
      processState: processState,
      titleMetadata: titleMetadata,
      startupIntent: startupIntent
    )
  }

  public mutating func updateRemoteCapabilitySessionID(_ sessionID: String?) {
    remoteCapabilitySessionID =
      SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(sessionID)
  }

  private enum CodingKeys: String, CodingKey {
    case launchIdentity
    case hostIntent
    case resolvedDisplayLabel
    case requestedRemoteCWD
    case reportedRemoteCWD
    case processState
    case titleMetadata
    case startupIntent
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let launchIdentity: SSHPaneLaunchIdentity
    if let decodedIdentity = try container.decodeIfPresent(
      SSHPaneLaunchIdentity.self,
      forKey: .launchIdentity
    ) {
      launchIdentity = decodedIdentity
    } else {
      launchIdentity = .manual(try container.decode(SSHHostIntent.self, forKey: .hostIntent))
    }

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
