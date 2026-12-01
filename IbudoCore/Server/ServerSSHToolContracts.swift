import Foundation

/// Owner receipt time and monotonic age prevent cached registrations becoming fresh on reattach.
public struct ServerSSHToolRead: Codable, Sendable {
  public let snapshot: RemoteToolSnapshotEvent?
  public let snapshotReceivedAt: Int64?
  public let snapshotAgeMilliseconds: Int64?

  public init(
    snapshot: RemoteToolSnapshotEvent?, snapshotReceivedAt: Int64?,
    snapshotAgeMilliseconds: Int64?
  ) {
    self.snapshot = snapshot
    self.snapshotReceivedAt = snapshotReceivedAt
    self.snapshotAgeMilliseconds = snapshotAgeMilliseconds
  }
}
