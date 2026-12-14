import Foundation

public struct SSHCapabilityConnectionGeneration: Codable, Sendable, Equatable, Hashable {
  private let value: UUID
  private let lifecycle: Lifecycle

  public init(id: UUID = UUID()) {
    self.value = id
    lifecycle = Lifecycle()
  }

  // Only the captured identity crosses the wire. Live lifecycle state stays with the owner.
  public init(from decoder: Decoder) throws {
    value = try decoder.singleValueContainer().decode(UUID.self)
    lifecycle = Lifecycle()
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(value)
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

  public func hash(into hasher: inout Hasher) { hasher.combine(value) }

  @_spi(SSHCapabilityLifecycle) public var isEnded: Bool { lifecycle.isEnded }

  @_spi(SSHCapabilityLifecycle) public func markEnded() { lifecycle.markEnded() }

  private final class Lifecycle: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false

    var isEnded: Bool { lock.withLock { ended } }

    func markEnded() { lock.withLock { ended = true } }
  }
}

public enum SSHCapabilityProcessRole: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
  case probe
  case upload
  case bootstrap
  case cleanup
  case primary
  case filesystem
  case git
}

public struct SSHCapabilityEventIdentity: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let generation: SSHCapabilityConnectionGeneration

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
  }
}
