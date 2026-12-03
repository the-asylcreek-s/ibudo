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

  public static func actionLabel(
    for request: ActionRequest,
    from map: EffectiveShortcutMap,
    regularShortcutLabel: (Shortcut) -> String
  ) -> String? {
    guard let binding = map.primaryBinding(for: request) else {
      return nil
    }

    return label(for: binding, regularShortcutLabel: regularShortcutLabel)
  }

  /// Drawable keys for a shortcut: modifier symbols in ⌃⌥⇧⌘ order, then the key.
  public static func keys(for shortcut: Shortcut, uppercasesKey: Bool = true) -> [String] {
    guard let components = Shortcut.components(from: shortcut.normalized) else {
      return [shortcut.normalized]
    }
    let modifiers = components.modifiers.enumerated().sorted {
      let (left, right) = (modifierRank($0.element), modifierRank($1.element))
      return left == right ? $0.offset < $1.offset : left < right
    }.map { modifierSymbol($0.element) }
    return modifiers + [keySymbol(components.key, uppercases: uppercasesKey)]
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

  private static func keySymbol(_ key: String, uppercases: Bool) -> String {
    switch key {
    case ShortcutKeyName.leftArrow: "←"
    case ShortcutKeyName.rightArrow: "→"
    case ShortcutKeyName.upArrow: "↑"
    case ShortcutKeyName.downArrow: "↓"
    case ShortcutKeyName.returnKey: "↩"
    case ShortcutKeyName.tab: "⇥"
    default: uppercases || key.count > 1 ? key.uppercased() : key
    }
  }
}
