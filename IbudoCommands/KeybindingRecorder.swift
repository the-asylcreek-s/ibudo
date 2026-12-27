import IbudoCore

/// What one key press does while a row records.
public struct KeybindingRecorder: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case any
    /// A 1–9 row: the modifiers count, with any of its numbers.
    case numbered
    case leaderKey
  }

  public enum Outcome: Equatable, Sendable {
    /// A leader sequence that is not finished.
    case more
    case refused(String)
    case finished(KeymapBindingTrigger)
  }

  public let kind: Kind
  private let leader: Shortcut
  /// The keys pressed after the leader key, or nil outside a leader sequence.
  public private(set) var leaderKeys: [String]?

  public init(kind: Kind, leader: Shortcut) {
    self.kind = kind
    self.leader = leader
  }

  /// `digit` is the number key pressed, whatever character it types.
  public mutating func press(_ shortcut: Shortcut, digit: Int? = nil) -> Outcome {
    guard let pressed = Shortcut.components(from: shortcut.normalized) else {
      return .refused(Self.unusable)
    }
    if let leaderKeys { return extend(leaderKeys, with: pressed) }
    if kind == .any && shortcut == leader {
      leaderKeys = []
      return .more
    }
    if let command = StandardMacCommand(shortcut: shortcut), let use = Self.use(of: command) {
      let keys = ShortcutDisplayLabel.keys(for: shortcut).joined()
      return .refused("macOS uses \(keys) to \(use). Try another.")
    }
    guard ShortcutKeyName.isSupportedShortcutKey(pressed.key) else {
      return .refused(Self.unusable)
    }
    guard pressed.modifiers.contains(where: { $0 != ShortcutModifierName.shift }) else {
      return .refused(missingModifier)
    }
    guard let parsed = try? RegularShortcutParser.parse(shortcut.normalized) else {
      return .refused(Self.unusable)
    }
    if kind == .numbered && !(1...9).contains(digit ?? 0) {
      return .refused("End with a number, such as ⌃1.")
    }
    return .finished(.shortcut(parsed))
  }

  private mutating func extend(_ keys: [String], with pressed: (modifiers: [String], key: String))
    -> Outcome
  {
    // The router compares `shift-g` with `g`, so a modifier in a sequence would never fire.
    guard pressed.modifiers.isEmpty else { return .refused("Press leader keys on their own.") }
    if pressed.key == ShortcutKeyName.returnKey && !keys.isEmpty {
      return .finished(.leaderSequence(LeaderSequence(keys: keys)))
    }
    guard ShortcutKeyName.isSupportedShortcutKey(pressed.key) else {
      return .refused(Self.unusable)
    }
    let longer = keys + [pressed.key]
    leaderKeys = longer
    return longer.count == 2 ? .finished(.leaderSequence(LeaderSequence(keys: longer))) : .more
  }

  private static let unusable = "ibùdó can't use that key."

  private var missingModifier: String {
    let ask = "Add ⌘, ⌃ or ⌥"
    guard kind == .any else { return "\(ask)." }
    // No full stop: it would read as part of the keys.
    return "\(ask), or start with \(ShortcutDisplayLabel.keys(for: leader).joined())"
  }

  private static func use(of command: StandardMacCommand) -> String? {
    switch command {
    case .quit: "quit ibùdó"
    case .hide: "hide ibùdó"
    case .minimize: "minimize the window"
    case .hideOthers: nil
    }
  }
}
