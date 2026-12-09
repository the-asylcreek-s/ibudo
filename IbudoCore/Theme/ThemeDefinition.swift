import Foundation

/// The source-agnostic colour contract. Theme sources (bundled, VS Code, Ghostty) all produce this.
public struct ThemeDefinition: Codable, Hashable, Sendable, Identifiable {
  public enum Appearance: String, Codable, Sendable {
    case dark
    case light
  }

  public struct Chrome: Codable, Hashable, Sendable {
    public var background: ThemeColor
    public var foreground: ThemeColor
    public var accent: ThemeColor
    public var selectedText: ThemeColor
    public var error: ThemeColor
    public var warning: ThemeColor
    public var success: ThemeColor

    public init(
      background: ThemeColor, foreground: ThemeColor, accent: ThemeColor,
      selectedText: ThemeColor, error: ThemeColor, warning: ThemeColor, success: ThemeColor
    ) {
      self.background = background
      self.foreground = foreground
      self.accent = accent
      self.selectedText = selectedText
      self.error = error
      self.warning = warning
      self.success = success
    }
  }

  public struct Terminal: Codable, Hashable, Sendable {
    public var background: ThemeColor?
    public var foreground: ThemeColor?
    public var cursor: ThemeColor?
    public var cursorText: ThemeColor?
    public var selectionBackground: ThemeColor?
    public var selectionForeground: ThemeColor?
    /// ANSI colours by index, 0...15. Missing entries fall back to the default theme.
    public var palette: [Int: ThemeColor]

    public init(
      background: ThemeColor? = nil, foreground: ThemeColor? = nil, cursor: ThemeColor? = nil,
      cursorText: ThemeColor? = nil, selectionBackground: ThemeColor? = nil,
      selectionForeground: ThemeColor? = nil, palette: [Int: ThemeColor] = [:]
    ) {
      self.background = background
      self.foreground = foreground
      self.cursor = cursor
      self.cursorText = cursorText
      self.selectionBackground = selectionBackground
      self.selectionForeground = selectionForeground
      self.palette = palette
    }

    private enum CodingKeys: String, CodingKey {
      case background, foreground, cursor, cursorText, selectionBackground, selectionForeground
      case palette
    }

    /// The palette is a JSON object keyed by index (`{"0": "#1d2021"}`); a bare `[Int: _]` would
    /// encode as an array on some Foundation versions.
    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      background = try container.decodeIfPresent(ThemeColor.self, forKey: .background)
      foreground = try container.decodeIfPresent(ThemeColor.self, forKey: .foreground)
      cursor = try container.decodeIfPresent(ThemeColor.self, forKey: .cursor)
      cursorText = try container.decodeIfPresent(ThemeColor.self, forKey: .cursorText)
      selectionBackground = try container.decodeIfPresent(
        ThemeColor.self, forKey: .selectionBackground)
      selectionForeground = try container.decodeIfPresent(
        ThemeColor.self, forKey: .selectionForeground)
      let raw =
        try container.decodeIfPresent([String: ThemeColor].self, forKey: .palette) ?? [:]
      palette = try Dictionary(
        uniqueKeysWithValues: raw.map { key, color in
          guard let index = Int(key), String(index) == key, (0...15).contains(index) else {
            throw DecodingError.dataCorruptedError(
              forKey: .palette, in: container,
              debugDescription: "Palette index must be 0...15, got \(key)")
          }
          return (index, color)
        })
    }

    public func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encodeIfPresent(background, forKey: .background)
      try container.encodeIfPresent(foreground, forKey: .foreground)
      try container.encodeIfPresent(cursor, forKey: .cursor)
      try container.encodeIfPresent(cursorText, forKey: .cursorText)
      try container.encodeIfPresent(selectionBackground, forKey: .selectionBackground)
      try container.encodeIfPresent(selectionForeground, forKey: .selectionForeground)
      try container.encode(
        Dictionary(uniqueKeysWithValues: palette.map { (String($0.key), $0.value) }),
        forKey: .palette)
    }
  }

  public struct SyntaxRule: Codable, Hashable, Sendable {
    public var scopes: [String]
    public var foreground: ThemeColor?
    public var fontStyle: String?

    public init(scopes: [String], foreground: ThemeColor? = nil, fontStyle: String? = nil) {
      self.scopes = scopes
      self.foreground = foreground
      self.fontStyle = fontStyle
    }
  }

  public var id: String
  public var name: String
  public var appearance: Appearance
  public var chrome: Chrome
  public var terminal: Terminal
  public var syntax: [SyntaxRule]

  public init(
    id: String, name: String, appearance: Appearance, chrome: Chrome, terminal: Terminal,
    syntax: [SyntaxRule] = []
  ) {
    self.id = id
    self.name = name
    self.appearance = appearance
    self.chrome = chrome
    self.terminal = terminal
    self.syntax = syntax
  }
}
