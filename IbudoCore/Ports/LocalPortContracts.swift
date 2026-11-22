import Foundation

public enum LocalPortContractLimits {
  public static let maxStringLength = 160
  public static let maxListCount = 256

  public static func bounded(_ value: String?) -> String? {
    guard let value else {
      return nil
    }

    return String(value.prefix(maxStringLength))
  }

  public static func bounded<Value>(_ values: [Value]) -> [Value] {
    Array(values.prefix(maxListCount))
  }

  public static func acceptedLocalCWD(_ value: String?) -> String? {
    guard let value else {
      return nil
    }

    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.hasPrefix("/") else {
      return nil
    }
    guard !trimmed.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
      return nil
    }

    return bounded(trimmed)
  }
}

public enum LocalPortScanStatus: String, Sendable, Codable, CaseIterable {
  case idle
  case refreshing
  case ready
  case empty
  case failed
  case partial
  case cancelled
  case unavailable
}

public enum LocalPortEndpointScope: String, Sendable, Codable, CaseIterable {
  case loopback
  case wildcard
  case interface
  case unknown
}

public enum LocalPortAddressFamily: String, Sendable, Codable, CaseIterable {
  case ipv4
  case ipv6
  case hostname
  case unknown
}

public enum LocalPortTransportProtocol: String, Sendable, Codable, CaseIterable {
  case tcp
}

public enum LocalPortMetadataQuality: String, Sendable, Codable, CaseIterable {
  case unavailable
  case partial
  case complete
}

public enum LocalPortRefreshReason: String, Sendable, Codable, CaseIterable {
  case initial
  case manual
  case contextChanged = "context_changed"
  case retry
}

public enum LocalPortDiagnosticCode: String, Sendable, Codable, CaseIterable {
  case portsScanUnavailable = "ports_scan_unavailable"
  case portsScanSpawnFailed = "ports_scan_spawn_failed"
  case portsScanTimeout = "ports_scan_timeout"
  case portsScanCancelled = "ports_scan_cancelled"
  case portsScanOutputLimit = "ports_scan_output_limit"
  case portsScanParseFailed = "ports_scan_parse_failed"
  case portsScanCommandFailed = "ports_scan_command_failed"
  case portsMetadataPartial = "ports_metadata_partial"
  case portsStaleResultDiscarded = "ports_stale_result_discarded"
}

public struct LocalPortRequestID: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = LocalPortContractLimits.bounded(rawValue) ?? ""
  }
}

public struct LocalPortListenerID: Sendable, Codable, Equatable, Hashable {
  public let rawValue: String

  public init(_ rawValue: String) {
    self.rawValue = LocalPortContractLimits.bounded(rawValue) ?? ""
  }

  public init(
    transport: LocalPortTransportProtocol,
    port: Int,
    pid: Int?,
    endpoints: [LocalPortEndpoint]
  ) {
    if let pid {
      self.init("\(transport.rawValue):\(port):pid:\(pid)")
      return
    }

    let endpointSet = Set(endpoints.map(\.identityComponent)).sorted().joined(separator: "|")
    self.init("\(transport.rawValue):\(port):endpoints:\(endpointSet)")
  }
}

public struct LocalPortEndpoint: Sendable, Codable, Equatable, Hashable {
  public let bindAddress: String
  public let addressFamily: LocalPortAddressFamily
  public let scope: LocalPortEndpointScope

  public var address: String {
    bindAddress
  }

  public init(
    bindAddress: String,
    addressFamily: LocalPortAddressFamily = .unknown,
    scope: LocalPortEndpointScope = .unknown
  ) {
    self.bindAddress =
      LocalPortContractLimits.bounded(bindAddress.trimmingCharacters(in: .whitespacesAndNewlines))
      ?? ""
    self.addressFamily = addressFamily
    self.scope = scope
  }

  public init(address: String, scope: LocalPortEndpointScope = .unknown) {
    self.init(bindAddress: address, addressFamily: .unknown, scope: scope)
  }

  private enum CodingKeys: String, CodingKey {
    case bindAddress
    case address
    case addressFamily
    case scope
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let bindAddress =
      try container.decodeIfPresent(String.self, forKey: .bindAddress)
      ?? container.decodeIfPresent(String.self, forKey: .address)
      ?? ""
    self.init(
      bindAddress: bindAddress,
      addressFamily: try container.decodeLossyEnum(
        LocalPortAddressFamily.self,
        forKey: .addressFamily,
        default: .unknown
      ),
      scope: try container.decodeLossyEnum(
        LocalPortEndpointScope.self,
        forKey: .scope,
        default: .unknown
      )
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(bindAddress, forKey: .bindAddress)
    try container.encode(addressFamily, forKey: .addressFamily)
    try container.encode(scope, forKey: .scope)
  }

  public var identityComponent: String {
    "\(scope.rawValue):\(addressFamily.rawValue):\(bindAddress.lowercased())"
  }
}

public struct LocalPortProcessMetadata: Sendable, Codable, Equatable {
  public let pid: Int?
  public let lsofCommandName: String?
  public let executableLabel: String?
  public let commandSummary: String?
  public let quality: LocalPortMetadataQuality

  public init(
    pid: Int? = nil,
    lsofCommandName: String? = nil,
    executableLabel: String? = nil,
    commandSummary: String? = nil,
    quality: LocalPortMetadataQuality = .unavailable
  ) {
    self.pid = pid
    self.lsofCommandName = LocalPortContractLimits.bounded(lsofCommandName)
    self.executableLabel = LocalPortContractLimits.bounded(executableLabel)
    self.commandSummary = Self.boundedRedactedSummary(commandSummary)
    self.quality = quality
  }

  private enum CodingKeys: String, CodingKey {
    case pid
    case lsofCommandName
    case executableLabel
    case commandSummary
    case quality
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      pid: try container.decodeIfPresent(Int.self, forKey: .pid),
      lsofCommandName: try container.decodeIfPresent(String.self, forKey: .lsofCommandName),
      executableLabel: try container.decodeIfPresent(String.self, forKey: .executableLabel),
      commandSummary: try container.decodeIfPresent(String.self, forKey: .commandSummary),
      quality: try container.decodeLossyEnum(
        LocalPortMetadataQuality.self,
        forKey: .quality,
        default: .unavailable
      )
    )
  }

  public static func boundedRedactedSummary(_ value: String?) -> String? {
    guard let value else {
      return nil
    }

    return LocalPortContractLimits.bounded(redactSensitiveArguments(in: value))
  }

  private static func redactSensitiveArguments(in value: String) -> String {
    let sanitized = commandRedaction.sanitizeNotificationText(value)
    let parts = sanitized.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    var redacted: [String] = []
    var shouldRedactNext = false

    for part in parts {
      if shouldRedactNext {
        redacted.append("<redacted>")
        shouldRedactNext = false
        continue
      }

      let lowercased = part.lowercased()
      if isSensitiveHeaderKey(part) {
        redacted.append(part)
        shouldRedactNext = true
      } else if let assignment = redactedAssignmentIfSensitive(part) {
        redacted.append(assignment)
      } else if isSensitiveFlag(lowercased) {
        redacted.append(part)
        shouldRedactNext = true
      } else {
        redacted.append(part)
      }
    }

    return redacted.joined(separator: " ")
  }

  private static func redactedAssignmentIfSensitive(_ value: String) -> String? {
    guard let separator = value.firstIndex(where: { $0 == "=" || $0 == ":" }) else {
      return nil
    }

    let key = String(value[..<separator])
    guard isSensitiveKey(key) else {
      return nil
    }

    return "\(value[..<value.index(after: separator)])<redacted>"
  }

  private static func isSensitiveFlag(_ value: String) -> Bool {
    guard value.hasPrefix("-") else {
      return false
    }
    return isSensitiveKey(value.trimmingCharacters(in: CharacterSet(charactersIn: "-")))
  }

  private static func isSensitiveHeaderKey(_ value: String) -> Bool {
    guard value.hasSuffix(":") else {
      return false
    }
    return isSensitiveKey(String(value.dropLast()))
  }

  private static func isSensitiveKey(_ value: String) -> Bool {
    commandRedaction.isSensitiveKey(value)
      || SensitiveDataRedaction.normalize(value).contains("cookie")
  }

  private static let commandRedaction = SensitiveDataRedaction(replacement: "<redacted>")
}

public struct LocalPortListener: Sendable, Codable, Equatable {
  public let id: LocalPortListenerID
  public let transport: LocalPortTransportProtocol
  public let port: Int
  public let endpoints: [LocalPortEndpoint]
  public let process: LocalPortProcessMetadata
  public let firstSeenAt: Date?
  public let lastSeenAt: Date?
  public let freshness: LocalPortFreshness?

  public init(
    transport: LocalPortTransportProtocol = .tcp,
    port: Int,
    endpoints: [LocalPortEndpoint],
    process: LocalPortProcessMetadata = LocalPortProcessMetadata(),
    firstSeenAt: Date? = nil,
    lastSeenAt: Date? = nil,
    freshness: LocalPortFreshness? = nil
  ) {
    self.transport = transport
    self.port = port
    self.endpoints = LocalPortContractLimits.bounded(endpoints)
    self.process = process
    self.firstSeenAt = firstSeenAt
    self.lastSeenAt = lastSeenAt
    self.freshness = freshness
    self.id = LocalPortListenerID(
      transport: transport,
      port: port,
      pid: process.pid,
      endpoints: self.endpoints
    )
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case transport
    case port
    case endpoints
    case process
    case firstSeenAt
    case lastSeenAt
    case freshness
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      transport: try container.decodeLossyEnum(
        LocalPortTransportProtocol.self,
        forKey: .transport,
        default: .tcp
      ),
      port: try container.decode(Int.self, forKey: .port),
      endpoints: try container.decodeIfPresent([LocalPortEndpoint].self, forKey: .endpoints) ?? [],
      process: try container.decodeIfPresent(LocalPortProcessMetadata.self, forKey: .process)
        ?? LocalPortProcessMetadata(),
      firstSeenAt: try container.decodeIfPresent(Date.self, forKey: .firstSeenAt),
      lastSeenAt: try container.decodeIfPresent(Date.self, forKey: .lastSeenAt),
      freshness: try container.decodeIfPresent(LocalPortFreshness.self, forKey: .freshness)
    )
  }
}

public struct LocalPortFreshness: Sendable, Codable, Equatable {
  public let refreshedAt: Date
  public let staleAfter: TimeInterval

  public init(refreshedAt: Date, staleAfter: TimeInterval) {
    self.refreshedAt = refreshedAt
    self.staleAfter = staleAfter
  }

  public func isStale(at date: Date = Date()) -> Bool {
    date.timeIntervalSince(refreshedAt) > staleAfter
  }
}

public struct LocalPortDiagnostic: Sendable, Codable, Equatable {
  public let code: LocalPortDiagnosticCode
  public let message: String?

  public init(code: LocalPortDiagnosticCode, message: String? = nil) {
    self.code = code
    self.message = LocalPortContractLimits.bounded(message)
  }
}

public struct LocalPortSnapshot: Sendable, Codable, Equatable {
  public let requestID: LocalPortRequestID?
  public let generation: Int
  public let status: LocalPortScanStatus
  public let scannedAt: Date?
  public let listeners: [LocalPortListener]
  public let freshness: LocalPortFreshness?
  public let diagnostics: [LocalPortDiagnostic]
  public let host: PortHost?

  public init(
    requestID: LocalPortRequestID? = nil,
    generation: Int = 0,
    status: LocalPortScanStatus = .idle,
    scannedAt: Date? = nil,
    listeners: [LocalPortListener] = [],
    freshness: LocalPortFreshness? = nil,
    diagnostics: [LocalPortDiagnostic] = [],
    host: PortHost? = nil
  ) {
    self.requestID = requestID
    self.generation = generation
    self.status = status
    self.scannedAt = scannedAt
    self.listeners = LocalPortContractLimits.bounded(listeners)
    self.freshness = freshness
    self.diagnostics = LocalPortContractLimits.bounded(diagnostics)
    self.host = host
  }

  private enum CodingKeys: String, CodingKey {
    case requestID
    case generation
    case status
    case scannedAt
    case listeners
    case freshness
    case diagnostics
    case host
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      requestID: try container.decodeIfPresent(LocalPortRequestID.self, forKey: .requestID),
      generation: try container.decodeIfPresent(Int.self, forKey: .generation) ?? 0,
      status: try container.decodeLossyEnum(
        LocalPortScanStatus.self,
        forKey: .status,
        default: .idle
      ),
      scannedAt: try container.decodeIfPresent(Date.self, forKey: .scannedAt),
      listeners: try container.decodeIfPresent([LocalPortListener].self, forKey: .listeners) ?? [],
      freshness: try container.decodeIfPresent(LocalPortFreshness.self, forKey: .freshness),
      diagnostics: try container.decodeIfPresent([LocalPortDiagnostic].self, forKey: .diagnostics)
        ?? [],
      host: try container.decodeIfPresent(PortHost.self, forKey: .host)
    )
  }
}

public struct LocalPortRemoteContextState: Sendable, Codable, Equatable {
  public let requestedRemoteCWD: RemoteLocation?
  public let reportedRemoteCWD: RemoteLocation?
  public let processState: SSHProcessState
  public let capabilityState: SSHRemoteCapabilityState

  public init(
    requestedRemoteCWD: RemoteLocation? = nil,
    reportedRemoteCWD: RemoteLocation? = nil,
    processState: SSHProcessState = .notStarted,
    capabilityState: SSHRemoteCapabilityState = .notStarted
  ) {
    self.requestedRemoteCWD = requestedRemoteCWD
    self.reportedRemoteCWD = reportedRemoteCWD
    self.processState = processState
    self.capabilityState = capabilityState
  }

  public var effectiveRemoteCWD: RemoteLocation? {
    reportedRemoteCWD ?? requestedRemoteCWD
  }

  private enum CodingKeys: String, CodingKey {
    case requestedRemoteCWD
    case reportedRemoteCWD
    case processState
    case capabilityState
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      requestedRemoteCWD: try container.decodeIfPresent(
        RemoteLocation.self, forKey: .requestedRemoteCWD),
      reportedRemoteCWD: try container.decodeIfPresent(
        RemoteLocation.self, forKey: .reportedRemoteCWD),
      processState: try container.decodeLossyEnum(
        SSHProcessState.self,
        forKey: .processState,
        default: .notStarted
      ),
      capabilityState: try container.decodeLossyEnum(
        SSHRemoteCapabilityState.self,
        forKey: .capabilityState,
        default: .notStarted
      )
    )
  }
}

public struct LocalPortRequestContext: Sendable, Codable, Equatable {
  public let workspaceID: WorkspaceID?
  public let workspaceTabID: WorkspaceTabID?
  public let paneContentID: PaneContentID?
  public let localCWD: String?
  public let remoteContextState: LocalPortRemoteContextState?

  public init(
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    localCWD: String? = nil,
    remoteContextState: LocalPortRemoteContextState? = nil
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.localCWD = LocalPortContractLimits.acceptedLocalCWD(localCWD)
    self.remoteContextState = remoteContextState
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case paneContentID
    case localCWD
    case remoteContextState
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      workspaceID: try container.decodeIfPresent(WorkspaceID.self, forKey: .workspaceID),
      workspaceTabID: try container.decodeIfPresent(WorkspaceTabID.self, forKey: .workspaceTabID),
      paneContentID: try container.decodeIfPresent(PaneContentID.self, forKey: .paneContentID),
      localCWD: try container.decodeIfPresent(String.self, forKey: .localCWD),
      remoteContextState: try container.decodeIfPresent(
        LocalPortRemoteContextState.self,
        forKey: .remoteContextState
      )
    )
  }

  public var localScanRoot: String? {
    guard let localCWD, !localCWD.isEmpty else {
      return nil
    }

    return localCWD
  }
}

public struct LocalPortRefreshRequest: Sendable, Codable, Equatable {
  public let requestID: LocalPortRequestID
  public let refreshGeneration: Int
  public let requestedAt: Date
  public let reason: LocalPortRefreshReason
  public let context: LocalPortRequestContext

  public init(
    requestID: LocalPortRequestID,
    refreshGeneration: Int,
    requestedAt: Date = Date(timeIntervalSince1970: 0),
    reason: LocalPortRefreshReason = .manual,
    context: LocalPortRequestContext = LocalPortRequestContext()
  ) {
    self.requestID = requestID
    self.refreshGeneration = refreshGeneration
    self.requestedAt = requestedAt
    self.reason = reason
    self.context = context
  }

  private enum CodingKeys: String, CodingKey {
    case requestID
    case refreshGeneration
    case requestedAt
    case reason
    case context
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      requestID: try container.decode(LocalPortRequestID.self, forKey: .requestID),
      refreshGeneration: try container.decodeIfPresent(Int.self, forKey: .refreshGeneration) ?? 0,
      requestedAt: try container.decodeIfPresent(Date.self, forKey: .requestedAt)
        ?? Date(timeIntervalSince1970: 0),
      reason: try container.decodeLossyEnum(
        LocalPortRefreshReason.self,
        forKey: .reason,
        default: .manual
      ),
      context: try container.decodeIfPresent(LocalPortRequestContext.self, forKey: .context)
        ?? LocalPortRequestContext()
    )
  }
}

extension KeyedDecodingContainer {
  fileprivate func decodeLossyEnum<Value>(
    _ type: Value.Type,
    forKey key: Key,
    default defaultValue: Value
  ) throws -> Value where Value: RawRepresentable, Value.RawValue == String {
    guard let rawValue = try decodeIfPresent(String.self, forKey: key) else {
      return defaultValue
    }
    return type.init(rawValue: rawValue) ?? defaultValue
  }
}
