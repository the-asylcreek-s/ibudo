import Foundation

public struct ModifierHintFlags: OptionSet, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  public static let command = Self(rawValue: 1 << 0)
  public static let control = Self(rawValue: 1 << 1)
  public static let shift = Self(rawValue: 1 << 2)
  public static let option = Self(rawValue: 1 << 3)
}

public struct ModifierHintState: Equatable, Sendable {
  public static let defaultDelay: TimeInterval = 0.5

  public private(set) var flags: ModifierHintFlags = []
  public private(set) var showHints = false

  public init() {}

  public mutating func update(
    flags: ModifierHintFlags,
    elapsedSinceHoldStart: TimeInterval,
    routeBlocked: Bool
  ) {
    self.flags = flags
    showHints =
      !routeBlocked
      && !flags.isDisjoint(with: [.command, .control])
      && elapsedSinceHoldStart >= Self.defaultDelay
  }
}
