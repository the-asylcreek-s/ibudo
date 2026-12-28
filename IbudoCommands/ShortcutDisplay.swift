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
      self.init(trigger: .shortcut(resolved.shortcut), leader: leader)
    case .leader(let resolved):
      self.init(trigger: .leaderSequence(resolved.sequence), leader: leader)
    }
  }

  public init(trigger: KeymapBindingTrigger, leader: ConfiguredLeaderShortcut?) {
    switch trigger {
    case .shortcut(let shortcut):
      self.init(strokes: [ShortcutDisplayLabel.keys(for: shortcut)])
    case .leaderSequence(let sequence):
      let leaderKeys = leader.map { ShortcutDisplayLabel.keys(for: $0.shortcut) } ?? ["<leader>"]
      let next = sequence.keys.map { ShortcutDisplayLabel.keys(for: Shortcut($0)) }
      self.init(strokes: [leaderKeys] + next, isLeaderSequence: true)
    }
  }

  /// The key an `input.send_key` keybinding sends.
  public init(sending key: InputKeyStroke) {
    self.init(strokes: [ShortcutDisplayLabel.keys(modifiers: key.modifiers, key: key.key)])
  }

  /// The keys in words, because VoiceOver may skip or misread symbols and punctuation.
  public var spokenText: String {
    strokes.map { stroke in
      // A small letter can be read as a word, such as "a".
      stroke.map { Self.spokenNames[$0] ?? ($0.count == 1 ? $0.uppercased() : $0) }
        .joined(separator: " ")
    }.joined(separator: ", then ")
  }

  private static let spokenNames = [
    "⌘": "Command", "⌃": "Control", "⌥": "Option", "⇧": "Shift",
    "←": "Left Arrow", "→": "Right Arrow", "↑": "Up Arrow", "↓": "Down Arrow",
    "↩": "Return", "⌫": "Delete", "⌦": "Forward Delete", "Esc": "Escape",
    ".": "Period", ",": "Comma", "/": "Slash", "\\": "Backslash", ";": "Semicolon",
    "'": "Quote", "`": "Backtick", "-": "Minus", "=": "Equals",
    "[": "Left Bracket", "]": "Right Bracket",
    "!": "Exclamation Mark", "@": "At Sign", "#": "Number Sign", "$": "Dollar Sign",
    "%": "Percent", "^": "Caret", "&": "Ampersand", "*": "Asterisk",
    "(": "Left Parenthesis", ")": "Right Parenthesis",
  ]
}
