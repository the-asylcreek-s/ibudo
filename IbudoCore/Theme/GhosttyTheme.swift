import Foundation

/// The colour keys of a Ghostty theme file.
public struct GhosttyThemeFile: Equatable, Sendable {
  /// ANSI colours by index, 0...15.
  public var palette: [Int: ThemeColor] = [:]
  public var background: ThemeColor?
  public var foreground: ThemeColor?
  public var cursorColor: ThemeColor?
  public var cursorText: ThemeColor?
  public var selectionBackground: ThemeColor?
  public var selectionForeground: ThemeColor?

  public init() {}
}

public enum GhosttyThemeParser {
  /// Reads `key = value` lines. Comments, unknown keys and values that are not hex colours
  /// (`cell-foreground`, X11 names) are ignored.
  public static func parse(_ text: String) -> GhosttyThemeFile {
    var file = GhosttyThemeFile()
    for line in text.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.hasPrefix("#"), let equals = trimmed.firstIndex(of: "=") else { continue }
      let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
      var value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
      value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

      switch key {
      case "palette":
        let parts = value.split(separator: "=", maxSplits: 1)
        if parts.count == 2, let index = Int(parts[0].trimmingCharacters(in: .whitespaces)),
          (0...15).contains(index), let color = hexColor(parts[1])
        {
          file.palette[index] = color
        }
      case "background": file.background = hexColor(value)
      case "foreground": file.foreground = hexColor(value)
      case "cursor-color": file.cursorColor = hexColor(value)
      case "cursor-text": file.cursorText = hexColor(value)
      case "selection-background": file.selectionBackground = hexColor(value)
      case "selection-foreground": file.selectionForeground = hexColor(value)
      default: break
      }
    }
    return file
  }

  /// Ghostty colours are opaque `#rrggbb` (or `rrggbb`).
  private static func hexColor<S: StringProtocol>(_ text: S) -> ThemeColor? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let digits = trimmed.hasPrefix("#") ? trimmed.dropFirst() : Substring(trimmed)
    guard digits.count == 6 || digits.count == 3 else { return nil }
    return ThemeColor(hex: String(digits))
  }
}

public enum GhosttyThemeMapper {
  public static func definition(
    id: String, name: String, from file: GhosttyThemeFile
  ) throws -> ThemeDefinition {
    guard let background = file.background else {
      throw ThemeError.missingRequiredColor("background")
    }
    guard let foreground = file.foreground else {
      throw ThemeError.missingRequiredColor("foreground")
    }
    let palette = file.palette
    return ThemeDefinition(
      id: id, name: name,
      appearance: background.isDarkBackground ? .dark : .light,
      chrome: ThemeDefinition.Chrome(
        background: background, foreground: foreground,
        accent: palette[4] ?? ThemeFallback.accent,
        selectedText: palette[11] ?? ThemeFallback.warning,
        error: palette[1] ?? ThemeFallback.error,
        warning: palette[3] ?? ThemeFallback.warning,
        success: palette[2] ?? ThemeFallback.success),
      terminal: ThemeDefinition.Terminal(
        background: background, foreground: foreground, cursor: file.cursorColor,
        cursorText: file.cursorText, selectionBackground: file.selectionBackground,
        selectionForeground: file.selectionForeground, palette: palette),
      syntax: syntaxRules(foreground: foreground, palette: palette))
  }

  /// Token colours from the ANSI palette. Bright colours first, as Gruvbox does, then the normal ones.
  public static func syntaxRules(
    foreground: ThemeColor, palette: [Int: ThemeColor]
  ) -> [ThemeDefinition.SyntaxRule] {
    typealias Rule = ThemeDefinition.SyntaxRule
    func color(_ index: Int) -> ThemeColor? { palette[index] ?? palette[index % 8] }
    let table: [(scopes: [String], index: Int, fontStyle: String?)] = [
      (["comment", "punctuation.definition.comment"], 8, "italic"),
      (["keyword", "storage", "storage.type", "storage.modifier"], 9, nil),
      (["string", "string.regexp"], 10, nil),
      (["constant", "constant.numeric", "support.constant"], 13, nil),
      (["entity.name.function", "support.function"], 14, nil),
      (["entity.name.type", "entity.name.class", "support.type", "support.class"], 11, nil),
      (["variable", "variable.parameter"], 12, nil),
      (["entity.name.tag", "entity.other.attribute-name"], 14, nil),
      (["invalid"], 1, nil),
    ]
    let rules = table.compactMap { entry in
      color(entry.index).map {
        Rule(scopes: entry.scopes, foreground: $0, fontStyle: entry.fontStyle)
      }
    }
    return [Rule(scopes: [], foreground: foreground)] + rules
  }
}
