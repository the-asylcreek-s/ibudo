import Foundation

@_silgen_name("getuid")
private func localControlGetUserID() -> UInt32

@_silgen_name("kill")
private func localControlKill(_ processID: Int32, _ signal: Int32) -> Int32

public struct LocalControlDiscoveryRecord: Codable, Equatable, Sendable {
  public static let maxStringLength = 512
  public static let maxSocketPathLength = 1024
  public static let maxCapabilitiesCount = 32
  public static let maxActionsCount = 256

  public let protocolName: String
  public let schemaVersion: Int
  public let appBootID: String
  public let instanceID: String
  public let pid: Int32
  public let bundleID: String
  public let socketPath: String
  public let startedAt: Date
  public let capabilities: [String]
  public let actions: [String]

  public init(
    protocolName: String,
    schemaVersion: Int,
    appBootID: String,
    instanceID: String,
    pid: Int32,
    bundleID: String,
    socketPath: String,
    startedAt: Date,
    capabilities: [String],
    actions: [String]
  ) {
    self.protocolName = protocolName
    self.schemaVersion = schemaVersion
    self.appBootID = appBootID
    self.instanceID = instanceID
    self.pid = pid
    self.bundleID = bundleID
    self.socketPath = socketPath
    self.startedAt = startedAt
    self.capabilities = capabilities
    self.actions = actions
  }

  enum CodingKeys: String, CodingKey {
    case protocolName = "protocol"
    case schemaVersion = "schema_version"
    case appBootID = "app_boot_id"
    case instanceID = "instance_id"
    case pid
    case bundleID = "bundle_id"
    case socketPath = "socket_path"
    case startedAt = "started_at"
    case capabilities
    case actions
  }
}

extension LocalControlDiscoveryRecord {
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    protocolName = try Self.boundedString(container, .protocolName)
    schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    appBootID = try Self.boundedString(container, .appBootID)
    instanceID = try Self.boundedString(container, .instanceID)
    pid = try container.decode(Int32.self, forKey: .pid)
    bundleID = try Self.boundedString(container, .bundleID)
    socketPath = try Self.boundedString(
      container,
      .socketPath,
      maxLength: Self.maxSocketPathLength
    )
    startedAt = try container.decode(Date.self, forKey: .startedAt)
    capabilities = try Self.boundedStringArray(
      container,
      .capabilities,
      maxCount: Self.maxCapabilitiesCount
    )
    actions = try Self.boundedStringArray(
      container,
      .actions,
      maxCount: Self.maxActionsCount
    )
  }

  private static func boundedString(
    _ container: KeyedDecodingContainer<CodingKeys>,
    _ key: CodingKeys,
    maxLength: Int = maxStringLength
  ) throws -> String {
    try LocalControlStringBounds.validate(
      container.decode(String.self, forKey: key),
      maxLength: maxLength
    )
  }

  private static func boundedStringArray(
    _ container: KeyedDecodingContainer<CodingKeys>,
    _ key: CodingKeys,
    maxCount: Int
  ) throws -> [String] {
    var values = try container.nestedUnkeyedContainer(forKey: key)
    if let count = values.count, count > maxCount {
      throw LocalControlRequestError(code: .invalidRequest)
    }

    var result: [String] = []
    while !values.isAtEnd {
      guard result.count < maxCount else {
        throw LocalControlRequestError(code: .invalidRequest)
      }
      result.append(
        try LocalControlStringBounds.validate(
          values.decode(String.self),
          maxLength: maxStringLength
        )
      )
    }
    return result
  }
}

public struct LocalControlEndpointFileMetadata: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case socket
    case regular
    case missing
    case other
  }

  public let ownerUserID: Int
  public let kind: Kind
  public let modificationDate: Date
  public let processID: Int32?

  public init(
    ownerUserID: Int,
    kind: Kind,
    modificationDate: Date,
    processID: Int32? = nil
  ) {
    self.ownerUserID = ownerUserID
    self.kind = kind
    self.modificationDate = modificationDate
    self.processID = processID
  }
}

public enum LocalControlEndpointConnectResult: Equatable, Sendable {
  case compatible(LocalControlDiscoveryRecord)
  case unreachable
  case controlUnavailable
  case unsupportedProtocol
}

public enum LocalControlDiscoveryProbeResult: Equatable, Sendable {
  case compatible(LocalControlDiscoveryRecord)
  case failure(LocalControlResponse)
}

public struct LocalControlDiscoveryProbe {
  public static let endpointFreshnessInterval: TimeInterval = 120
  public static let socketName = "c.sock"

  public let environment: [String: String]
  public let discoveryRecord: () -> LocalControlDiscoveryRecord?
  public let fileMetadata: (String) -> LocalControlEndpointFileMetadata?
  public let processIsAlive: (Int32) -> Bool
  public let connect: (String) -> LocalControlEndpointConnectResult
  public let currentUserID: Int
  public let now: () -> Date

  public init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    discoveryRecord: @escaping () -> LocalControlDiscoveryRecord?,
    fileMetadata: @escaping (String) -> LocalControlEndpointFileMetadata?,
    processIsAlive: @escaping (Int32) -> Bool,
    connect: @escaping (String) -> LocalControlEndpointConnectResult,
    currentUserID: Int,
    now: @escaping () -> Date
  ) {
    self.environment = environment
    self.discoveryRecord = discoveryRecord
    self.fileMetadata = fileMetadata
    self.processIsAlive = processIsAlive
    self.connect = connect
    self.currentUserID = currentUserID
    self.now = now
  }

  public static func helperProbe(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    currentUserID: Int = LocalControlDiscoveryProbe.defaultCurrentUserID(),
    namespace: String = "Ibudo",
    runtimeDirectory: URL? = nil,
    discoveryRecordURL: URL? = nil,
    connect: @escaping (String) -> LocalControlEndpointConnectResult,
    now: @escaping () -> Date = { Date() }
  ) -> LocalControlDiscoveryProbe {
    let resolvedDirectory =
      runtimeDirectory
      ?? URL(fileURLWithPath: "/tmp/ibudo-\(currentUserID)", isDirectory: true)
    let selectedNamespace = environment["IBUDO_NAMESPACE"].flatMap { $0.isEmpty ? nil : $0 }
      ?? namespace
    let resolvedDiscoveryRecordURL = discoveryRecordURL ?? (
      selectedNamespace.isEmpty || selectedNamespace == "." || selectedNamespace == ".."
        || selectedNamespace.contains("/") || selectedNamespace.contains("\0")
      ? nil
      : resolvedDirectory.appendingPathComponent(selectedNamespace, isDirectory: true)
        .appendingPathComponent("endpoint.json")
    )
    return LocalControlDiscoveryProbe(
      environment: environment,
      discoveryRecord: {
        resolvedDiscoveryRecordURL.flatMap { readDiscoveryRecord(at: $0, currentUserID: currentUserID) }
      },
      fileMetadata: {
        defaultFileMetadata(forPath: $0, discoveryRecordURL: resolvedDiscoveryRecordURL)
      },
      processIsAlive: defaultProcessIsAlive,
      connect: connect,
      currentUserID: currentUserID,
      now: now
    )
  }

  public static func defaultCurrentUserID() -> Int {
    Int(localControlGetUserID())
  }

  public func probe(
    requestID: String? = nil,
    expectedAppBootID: String? = nil
  ) -> LocalControlDiscoveryProbeResult {
    if let socketPath = environment["IBUDO_SOCKET_PATH"], !socketPath.isEmpty {
      return classify(
        record: nil,
        socketPath: socketPath,
        requestID: requestID,
        expectedAppBootID: expectedAppBootID,
        requireRecord: false
      )
    }

    guard let record = discoveryRecord() else {
      return failure(requestID: requestID, code: .appUnavailable)
    }
    return classify(
      record: record,
      socketPath: record.socketPath,
      requestID: requestID,
      expectedAppBootID: expectedAppBootID,
      requireRecord: true
    )
  }

  private func classify(
    record: LocalControlDiscoveryRecord?,
    socketPath: String,
    requestID: String?,
    expectedAppBootID: String?,
    requireRecord: Bool
  ) -> LocalControlDiscoveryProbeResult {
    if let record {
      guard record.protocolName == LocalControlProtocol.name,
        record.schemaVersion == LocalControlProtocol.schemaVersion
      else {
        return failure(requestID: requestID, code: .unsupportedProtocol)
      }
      guard expectedAppBootID == nil || record.appBootID == expectedAppBootID else {
        return failure(requestID: requestID, code: .appUnavailable)
      }
    } else if requireRecord {
      return failure(requestID: requestID, code: .appUnavailable)
    }

    guard let metadata = fileMetadata(socketPath) else {
      return failure(requestID: requestID, code: .appUnavailable)
    }
    guard metadata.ownerUserID == currentUserID, metadata.kind == .socket else {
      return failure(requestID: requestID, code: .appUnavailable)
    }
    if record != nil, !isFreshEndpoint(metadata) {
      return failure(requestID: requestID, code: .appUnavailable)
    }
    if let processID = record?.pid ?? metadata.processID,
      !processIsAlive(processID)
    {
      return failure(requestID: requestID, code: .appUnavailable)
    }
    switch connect(socketPath) {
    case .compatible(let endpoint):
      guard endpoint.protocolName == LocalControlProtocol.name,
        endpoint.schemaVersion == LocalControlProtocol.schemaVersion
      else {
        return failure(requestID: requestID, code: .unsupportedProtocol)
      }
      if let expectedAppBootID, endpoint.appBootID != expectedAppBootID {
        return failure(requestID: requestID, code: .appUnavailable)
      }
      if !processIsAlive(endpoint.pid) {
        return failure(requestID: requestID, code: .appUnavailable)
      }
      return .compatible(endpoint)
    case .unreachable:
      return failure(requestID: requestID, code: .appUnavailable)
    case .controlUnavailable:
      return failure(requestID: requestID, code: .controlUnavailable)
    case .unsupportedProtocol:
      return failure(requestID: requestID, code: .unsupportedProtocol)
    }
  }

  private func isFreshEndpoint(_ metadata: LocalControlEndpointFileMetadata) -> Bool {
    now().timeIntervalSince(metadata.modificationDate) <= Self.endpointFreshnessInterval
  }

  private func failure(
    requestID: String?,
    code: LocalControlErrorCode
  ) -> LocalControlDiscoveryProbeResult {
    .failure(LocalControlResponse.failure(requestID: requestID, code: code))
  }

  private static func readDiscoveryRecord(
    at url: URL, currentUserID: Int = defaultCurrentUserID()
  ) -> LocalControlDiscoveryRecord? {
    guard LocalControlDiscoverySecurity.isTrustedRecord(url, currentUserID: currentUserID),
      let data = try? Data(contentsOf: url) else {
      return nil
    }
    return try? JSONDecoder.localControl.decode(LocalControlDiscoveryRecord.self, from: data)
  }

  private static func defaultFileMetadata(
    forPath path: String,
    discoveryRecordURL: URL?
  ) -> LocalControlEndpointFileMetadata? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
      return nil
    }

    let kind: LocalControlEndpointFileMetadata.Kind
    switch attributes[.type] as? FileAttributeType {
    case .typeSocket:
      kind = .socket
    case .typeRegular:
      kind = .regular
    case nil:
      kind = .missing
    default:
      kind = .other
    }

    let ownerUserID = (attributes[.ownerAccountID] as? NSNumber)?.intValue ?? -1
    let modificationDate = (attributes[.modificationDate] as? Date) ?? .distantPast
    let processID = defaultDiscoveryRecordProcessID(
      socketPath: path,
      discoveryRecordURL: discoveryRecordURL
    )
    return LocalControlEndpointFileMetadata(
      ownerUserID: ownerUserID,
      kind: kind,
      modificationDate: modificationDate,
      processID: processID
    )
  }

  private static func defaultDiscoveryRecordProcessID(
    socketPath: String,
    discoveryRecordURL: URL?
  ) -> Int32? {
    guard let discoveryRecordURL, let record = readDiscoveryRecord(at: discoveryRecordURL),
      record.protocolName == LocalControlProtocol.name,
      record.schemaVersion == LocalControlProtocol.schemaVersion,
      record.socketPath == socketPath
    else {
      return nil
    }
    return record.pid
  }

  private static func defaultProcessIsAlive(_ processID: Int32) -> Bool {
    localControlKill(processID, 0) == 0
  }
}
