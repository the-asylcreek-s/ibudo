import Foundation

/// Owner receipt time and monotonic age prevent cached registrations becoming fresh on reattach.
public struct ServerSSHToolRead: Codable, Sendable {
  public let snapshot: RemoteToolSnapshotEvent?
  public let comments: [String]
  public let snapshotReceivedAt: Int64?
  public let snapshotAgeMilliseconds: Int64?

  public init(
    snapshot: RemoteToolSnapshotEvent?, comments: [String], snapshotReceivedAt: Int64?,
    snapshotAgeMilliseconds: Int64?
  ) {
    self.snapshot = snapshot
    self.comments = comments
    self.snapshotReceivedAt = snapshotReceivedAt
    self.snapshotAgeMilliseconds = snapshotAgeMilliseconds
  }
}

/// Flat original helper frame plus the owner's original comment deadline.
public struct ServerSSHToolCommentClaim: Decodable, Sendable {
  public let frame: RemoteCapabilityFrame
  public let expiresAt: Int64
  public let remainingMilliseconds: Int64

  private enum CodingKeys: String, CodingKey { case expiresAt, remainingMilliseconds }

  public init(from decoder: any Decoder) throws {
    frame = try RemoteCapabilityFrame(from: decoder)
    let values = try decoder.container(keyedBy: CodingKeys.self)
    expiresAt = try values.decode(Int64.self, forKey: .expiresAt)
    remainingMilliseconds = try values.decode(Int64.self, forKey: .remainingMilliseconds)
  }

  public func permitsDelivery(elapsed: TimeInterval, now: Date = Date()) -> Bool {
    return remainingMilliseconds > 0 && remainingMilliseconds <= 5_000
      && elapsed >= 0 && elapsed * 1_000 < Double(remainingMilliseconds)
      && now.timeIntervalSince1970 * 1_000 < Double(expiresAt)
  }
}
