/// The one reading of a keybinding's keys, for the file loaders and for keys recorded in Settings.
public enum RegularShortcutParser {
  public static func parse(_ rawShortcut: String) throws -> Shortcut {
    guard let components = Shortcut.components(from: rawShortcut) else {
      throw RegularShortcutValidationError(summary: "Invalid keybinding")
    }

    let modifiers = try components.modifiers.map { modifier in
      guard let canonical = ShortcutModifierName.canonicalModifier(for: modifier) else {
        throw RegularShortcutValidationError(summary: "Invalid keybinding modifier")
      }
      return canonical
    }
    guard Set(modifiers).count == modifiers.count else {
      throw RegularShortcutValidationError(summary: "Duplicate keybinding modifier")
    }

    let canonicalKey = ShortcutKeyName.canonicalKey(for: components.key)
    guard ShortcutKeyName.isSupportedShortcutKey(canonicalKey) else {
      throw RegularShortcutValidationError(summary: "Invalid keybinding key")
    }
    guard !modifiers.isEmpty || !ShortcutKeyName.requiresModifier(canonicalKey) else {
      throw RegularShortcutValidationError(summary: "Keybinding requires a modifier")
    }

    let sortedModifiers = ShortcutModifierName.sorted(modifiers)
    return Shortcut((sortedModifiers + [canonicalKey]).joined(separator: "-"))
  }
}

public struct RegularShortcutValidationError: Error {
  public let summary: String
}
