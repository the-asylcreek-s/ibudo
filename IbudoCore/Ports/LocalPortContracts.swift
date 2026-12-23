import Foundation

public enum LocalPortScanStatus: String, Sendable, Codable, CaseIterable {
  case idle
  case ready
  case empty
  case unavailable
  case notConnected
  case helperNotReady
  case helperOutdated
}

public struct LocalPortEndpoint: Decodable, Equatable, Hashable, Sendable {
  public let address: String
  /// Absent on the wire for IPv4. It tells an IPv6 `*` from an IPv4 one.
  public let ipv6: Bool?

  public init(address: String, ipv6: Bool? = nil) {
    self.address = address
    self.ipv6 = ipv6
  }
}

/// One port held by one process, as the scanning host reports it.
public struct LocalPortListener: Decodable, Equatable, Identifiable, Sendable {
  public let port: Int
  public let pid: Int?
  public let command: String?
  public let endpoints: [LocalPortEndpoint]

  public init(port: Int, pid: Int? = nil, command: String? = nil, endpoints: [LocalPortEndpoint]) {
    self.port = port
    self.pid = pid
    self.command = command
    self.endpoints = endpoints
  }

  public var id: String {
    "tcp:\(port):pid:\(pid.map(String.init) ?? "unknown")"
  }

  private enum CodingKeys: String, CodingKey {
    case port
    case pid
    case command
    case endpoints = "addresses"
  }
}

public struct LocalPortSnapshot: Equatable, Sendable {
  public let status: LocalPortScanStatus
  public let scannedAt: Date?
  public let listeners: [LocalPortListener]
  /// The owning server, unless the list is an SSH host's.
  public let host: PortHost?
  public let target: PortScanTarget?

  public init(
    status: LocalPortScanStatus = .idle,
    scannedAt: Date? = nil,
    listeners: [LocalPortListener] = [],
    host: PortHost? = nil,
    target: PortScanTarget? = nil
  ) {
    self.status = status
    self.scannedAt = scannedAt
    self.listeners = listeners
    self.host = host
    self.target = target
  }
}
