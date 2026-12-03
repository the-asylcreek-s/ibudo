import IbudoCore

/// A shortcut split into drawable keys. Each stroke is one key press (or chord); keys inside a
/// stroke are shown tight together, strokes are spaced apart.
public struct ShortcutDisplay: Equatable, Sendable {
  public let strokes: [[String]]
  /// When true, `strokes[0]` is the configured leader key and the rest is the sequence.
  public let isLeaderSequence: Bool

  public init(strokes: [[String]], isLeaderSequence: Bool = false) {
    self.strokes = strokes
    self.isLeaderSequence = isLeaderSequence
  }

  public init(binding: EffectivePrimaryBinding, leader: ConfiguredLeaderShortcut?) {
    switch binding {
    case .shortcut(let resolved):
      self.init(strokes: [ShortcutDisplayLabel.keys(for: resolved.shortcut)])
    case .leader(let resolved):
      let leaderKeys = leader.map { ShortcutDisplayLabel.keys(for: $0.shortcut) } ?? ["<leader>"]
      let sequence = resolved.sequence.keys.map {
        ShortcutDisplayLabel.keys(for: Shortcut($0), uppercasesKey: false)
      }
      self.init(strokes: [leaderKeys] + sequence, isLeaderSequence: true)
    }
  }
}
