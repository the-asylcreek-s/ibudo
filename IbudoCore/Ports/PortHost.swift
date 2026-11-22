import Foundation

/// The scanner sets locality from its transport, never from a server's claim.
public struct PortHost: Sendable, Codable, Equatable {
  public let identity: ServerIdentity
  public let name: String
  public let isLocal: Bool

  public init(identity: ServerIdentity, name: String, isLocal: Bool) {
    self.identity = identity
    self.name = name
    self.isLocal = isLocal
  }
}
