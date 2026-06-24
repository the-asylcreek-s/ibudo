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
}
