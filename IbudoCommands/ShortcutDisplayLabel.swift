import IbudoCore

public enum ShortcutDisplayLabel {
  public static func label(
    for binding: EffectivePrimaryBinding,
    regularShortcutLabel: (Shortcut) -> String
  ) -> String {
    switch binding {
    case .shortcut(let binding):
      regularShortcutLabel(binding.shortcut)
    case .leader(let binding):
      label(for: binding.sequence)
    }
  }

  public static func label(for sequence: LeaderSequence) -> String {
    (["<leader>"] + sequence.keys).joined(separator: " ")
  }

  public static func actionLabels(
    from map: EffectiveShortcutMap,
    regularShortcutLabel: (Shortcut) -> String
  ) -> [ActionID: String] {
    var labels: [ActionID: String] = [:]

    for binding in map.allBindings() where labels[binding.actionID] == nil {
      labels[binding.actionID] = label(
        for: .shortcut(binding),
        regularShortcutLabel: regularShortcutLabel
      )
    }

    for binding in map.allLeaderBindings() where labels[binding.actionID] == nil {
      labels[binding.actionID] = label(
        for: .leader(binding),
        regularShortcutLabel: regularShortcutLabel
      )
    }

    return labels
  }

  /// Drawable keys for a shortcut: modifier symbols in ⌃⌥⇧⌘ order, then the key. A letter is lower
  /// case even with ⇧, because a capital on its own reads as ⇧ and that letter.
  public static func keys(for shortcut: Shortcut) -> [String] {
    guard let components = Shortcut.components(from: shortcut.normalized) else {
      return [shortcut.normalized]
    }
    return keys(modifiers: components.modifiers, key: components.key)
  }

  static func keys(modifiers: [String], key: String) -> [String] {
    let symbols = modifiers.enumerated().sorted {
      let (left, right) = (modifierRank($0.element), modifierRank($1.element))
      return left == right ? $0.offset < $1.offset : left < right
    }.map { modifierSymbol($0.element) }
    return symbols + [keySymbol(key)]
  }

  private static func modifierSymbol(_ modifier: String) -> String {
    switch modifier {
    case ShortcutModifierName.command: "⌘"
    case ShortcutModifierName.control: "⌃"
    case ShortcutModifierName.option: "⌥"
    case ShortcutModifierName.shift: "⇧"
    default: modifier
    }
  }

  private static func modifierRank(_ modifier: String) -> Int {
    switch modifier {
    case ShortcutModifierName.control: 0
    case ShortcutModifierName.option: 1
    case ShortcutModifierName.shift: 2
    case ShortcutModifierName.command: 3
    default: 4
    }
  }

  private static func keySymbol(_ key: String) -> String {
    switch key {
    case ShortcutKeyName.leftArrow: "←"
    case ShortcutKeyName.rightArrow: "→"
    case ShortcutKeyName.upArrow: "↑"
    case ShortcutKeyName.downArrow: "↓"
    case ShortcutKeyName.returnKey: "↩"
    case ShortcutKeyName.tab: "Tab"
    case ShortcutKeyName.space: "Space"
    case ShortcutKeyName.backspace: "⌫"
    case ShortcutKeyName.delete: "⌦"
    case ShortcutKeyName.escape: "Esc"
    case InputKeyName.home: "Home"
    case InputKeyName.end: "End"
    case InputKeyName.pageUp: "Page Up"
    case InputKeyName.pageDown: "Page Down"
    default: key.count > 1 ? key.uppercased() : key
    }
  }
}
