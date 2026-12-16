import Foundation

public struct ServerSSHToolRead: Codable, Sendable {
  public let snapshot: RemoteToolSnapshotEvent?
  /// The server's global tools counter read before the snapshot; nil from a server that omits it.
  public let toolsRevision: UInt64?

  public init(snapshot: RemoteToolSnapshotEvent?, toolsRevision: UInt64? = nil) {
    self.snapshot = snapshot
    self.toolsRevision = toolsRevision
  }
}
