import Foundation

public struct ServerSSHToolRead: Codable, Sendable {
  public let snapshot: RemoteToolSnapshotEvent?

  public init(snapshot: RemoteToolSnapshotEvent?) {
    self.snapshot = snapshot
  }
}
