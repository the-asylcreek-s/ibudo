import Foundation

/// Installation ownership is durable; the epoch changes whenever its process is replaced.
public struct ServerIdentity: Codable, Hashable, Sendable {
  public let serverID: String
  public let epoch: String

  public init(serverID: String, epoch: String) {
    self.serverID = serverID
    self.epoch = epoch
  }
}

/// A resource must be resolved through its owning installation.
public struct ServerResourceReference: Codable, Hashable, Sendable {
  public let serverID: String
  public let resourceID: String

  public init(serverID: String, resourceID: String) {
    self.serverID = serverID
    self.resourceID = resourceID
  }
}

public struct ServerChangeCursor: Equatable, Sendable {
  public let identity: ServerIdentity
  public let revision: UInt64

  public init(identity: ServerIdentity, revision: UInt64) {
    self.identity = identity
    self.revision = revision
  }
}

public struct ServerInfo: Decodable, Sendable {
  public let hostname: String
  public let home: String
  public let os: String
  public let deviceKind: String?
  public let methods: [String]
  public let serverOwnedStorage: Bool?
  public let directOwnerGUI: Bool?
  public let hostDefaults: Bool?
  public let inputAcknowledgements: Bool?
  public let whenLastPaneExits: TerminalLastPaneExitPolicy?
  public let sessionLayoutCleanup: Bool?
  /// Domains `changes.wait` accepts beyond the original set. Absent on older servers.
  public let changeDomains: [String]?
  /// The owner's programs, in its order. Absent on older servers.
  public let programs: [TerminalProgram]?
}

public struct ServerHandshake: Sendable {
  public let info: ServerInfo
  public let cursor: ServerChangeCursor

  public init(info: ServerInfo, cursor: ServerChangeCursor) {
    self.info = info
    self.cursor = cursor
  }
}

/// The wire versions this build speaks. Terminal versions are an inclusive range; the service
/// envelope version must match exactly.
public enum ServerProtocol {
  public static let minimumTerminalVersion = 3
  public static let terminalVersion = 3
  public static let envelopeVersion = 1
  public static let terminalRange = minimumTerminalVersion...terminalVersion

  /// A peer that sends no minimum (or 0, as the Go server does) speaks only its current version.
  /// A malformed range is nil.
  public static func peerTerminalRange(minimum: Int?, current: Int) -> ClosedRange<Int>? {
    let low = minimum.flatMap { $0 == 0 ? nil : $0 } ?? current
    guard low >= 1, low <= current else { return nil }
    return low...current
  }
}

public enum ServerWireVersionMismatch: String, Equatable, Sendable {
  case viewerLower = "viewer_version_lower"
  case remoteLower = "remote_version_lower"

  public init?(viewer: Int, remote: Int) {
    guard viewer != remote else { return nil }
    self = viewer < remote ? .viewerLower : .remoteLower
  }

  /// Nil when the ranges overlap; otherwise names the side whose highest version is too low.
  public init?(viewer: ClosedRange<Int>, remote: ClosedRange<Int>) {
    if viewer.upperBound < remote.lowerBound {
      self = .viewerLower
    } else if remote.upperBound < viewer.lowerBound {
      self = .remoteLower
    } else {
      return nil
    }
  }
}

public enum ServerServiceError: Error, Equatable, Sendable {
  case unsupported
  case versionMismatch(ServerWireVersionMismatch)
  case invalidResponse
  case staleIdentity
  case requestMismatch
  case tooLarge
  case timeout
  case disconnected
  case transport(Int32)
  case remote(code: String, message: String)
  case remoteWithPhase(code: String, message: String, phase: String)
}

public struct ServerServiceResult<Value: Sendable>: Sendable {
  public let value: Value
  public let cursor: ServerChangeCursor

  public init(value: Value, cursor: ServerChangeCursor) {
    self.value = value
    self.cursor = cursor
  }
}
