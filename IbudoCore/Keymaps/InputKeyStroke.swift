public struct InputKeyStroke: Equatable, Hashable, Sendable {
  public let normalized: String
  public let modifiers: [String]
  public let key: String

  public init?(_ rawValue: String) {
    guard let components = Self.components(from: rawValue) else {
      return nil
    }

    let modifiers = components.modifiers.compactMap(ShortcutModifierName.canonicalModifier(for:))
    guard modifiers.count == components.modifiers.count, Set(modifiers).count == modifiers.count
    else {
      return nil
    }

    guard let key = InputKeyName.canonicalKey(for: components.key) else {
      return nil
    }

    let sortedModifiers = ShortcutModifierName.sorted(modifiers)
    let normalizedValue = (sortedModifiers + [key]).joined(separator: "-")
    let shortcut = Shortcut(normalizedValue)
    self.normalized = shortcut.normalized
    self.modifiers = sortedModifiers
    self.key = key
  }

  private static func components(from rawValue: String) -> (modifiers: [String], key: String)? {
    guard !rawValue.isEmpty, rawValue.allSatisfy({ !$0.isWhitespace }) else {
      return nil
    }

    guard let shortcutComponents = Shortcut.components(from: rawValue) else {
      return nil
    }
    let shortcutModifiers = shortcutComponents.modifiers.compactMap(
      ShortcutModifierName.canonicalModifier(for:))
    if shortcutModifiers.count == shortcutComponents.modifiers.count,
      InputKeyName.canonicalKey(for: shortcutComponents.key) != nil
    {
      return shortcutComponents
    }

    let lowercased = rawValue.lowercased()
    let parts = lowercased.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
    for keyStartIndex in parts.indices {
      let keyCandidate = parts[keyStartIndex...].joined(separator: "-")
      guard InputKeyName.canonicalKey(for: keyCandidate) != nil else {
        continue
      }
      return (Array(parts[..<keyStartIndex]), keyCandidate)
    }

    return shortcutComponents
  }
}

public enum InputKeyName {
  public static let tab = "tab"
  public static let returnKey = "return"
  public static let enter = "enter"
  public static let escape = "escape"
  public static let backspace = "backspace"
  public static let delete = "delete"
  public static let space = "space"
  public static let leftArrow = "left"
  public static let rightArrow = "right"
  public static let upArrow = "up"
  public static let downArrow = "down"
  public static let home = "home"
  public static let end = "end"
  public static let pageUp = "page-up"
  public static let pageDown = "page-down"

  /// Keys a terminal can be sent that no keybinding can use.
  public static let keyNamesByKeyCode: [UInt16: String] = [
    115: home, 119: end, 116: pageUp, 121: pageDown,
  ]

  /// The key on a US keyboard for each name, the lowest code where two keys share one.
  public static let keyCodes: [String: UInt16] = [
    ShortcutKeyName.baseKeyNamesByKeyCode, ShortcutKeyName.keyNamesByKeyCode, keyNamesByKeyCode,
  ].joined().reduce(into: [:]) { keyCodes, key in
    keyCodes[key.value] = min(key.key, keyCodes[key.value] ?? key.key)
  }

  public static func canonicalKey(for key: String) -> String? {
    switch key {
    case home, end, pageUp, pageDown:
      return key
    case "esc":
      return ShortcutKeyName.escape
    default:
      let canonicalKey = ShortcutKeyName.canonicalKey(for: key)
      return ShortcutKeyName.isSupportedShortcutKey(canonicalKey) ? canonicalKey : nil
    }
  }
}
