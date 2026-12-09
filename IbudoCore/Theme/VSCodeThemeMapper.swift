import Foundation

/// Maps a VS Code colour theme file (JSON or JSONC, with `include` chains) to a `ThemeDefinition`.
public enum VSCodeThemeMapper {
  static let maxIncludeDepth = 8

  /// - Parameters:
  ///   - id: stored as `ThemeDefinition.id`; sources pass it source-qualified.
  ///   - name: defaults to the theme's own `name`, then the file name.
  ///   - root: the directory `fileURL` and every `include` must stay inside.
  ///   - uiTheme: the extension manifest's `uiTheme`, used when the file has no `type`.
  public static func definition(
    id: String, name: String? = nil, fileURL: URL, within root: URL,
    uiTheme: ThemeDefinition.Appearance? = nil,
    read: (URL) throws -> Data = { try Data(contentsOf: $0) }
  ) throws -> ThemeDefinition {
    guard ThemeFiles.isWithin(fileURL, root: root) else { throw ThemeError.includeOutsideRoot }
    var visited: Set<String> = []
    let raw = try load(fileURL, root: root, depth: 0, visited: &visited, read: read)

    guard let background = raw.color("editor.background") else {
      throw ThemeError.missingRequiredColor("editor.background")
    }
    guard
      let foreground = raw.color("editor.foreground", over: background)
        ?? raw.color("foreground", over: background)
    else {
      throw ThemeError.missingRequiredColor("editor.foreground")
    }

    return ThemeDefinition(
      id: id,
      name: name ?? raw.name ?? fileURL.deletingPathExtension().lastPathComponent,
      appearance: raw.appearance(declaredByUITheme: uiTheme, background: background),
      chrome: chrome(raw, background: background, foreground: foreground),
      terminal: terminal(raw, background: background, foreground: foreground),
      syntax: syntax(raw, background: background))
  }

  // MARK: - Chrome

  /// One function per source so new chrome tokens need one edit here.
  private static func chrome(
    _ raw: RawTheme, background: ThemeColor, foreground: ThemeColor
  ) -> ThemeDefinition.Chrome {
    func first(_ keys: [String], fallback: ThemeColor) -> ThemeColor {
      keys.lazy.compactMap { raw.color($0, over: background) }.first ?? fallback
    }
    let accent = first(
      ["textLink.foreground", "button.background", "focusBorder", "terminal.ansiBlue"],
      fallback: ThemeFallback.accent)
    return ThemeDefinition.Chrome(
      background: background, foreground: foreground, accent: accent,
      selectedText: first(
        [
          "list.activeSelectionForeground", "list.highlightForeground", "terminal.ansiBrightYellow",
        ],
        fallback: accent),
      error: first(
        ["editorError.foreground", "errorForeground", "terminal.ansiRed"],
        fallback: ThemeFallback.error),
      warning: first(
        ["editorWarning.foreground", "terminal.ansiYellow"], fallback: ThemeFallback.warning),
      success: first(
        [
          "gitDecoration.addedResourceForeground", "testing.iconPassed",
          "editorGutter.addedBackground", "terminal.ansiGreen",
        ],
        fallback: ThemeFallback.success))
  }

  // MARK: - Terminal

  private static let ansiNames = [
    "Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White",
  ]

  private static func terminal(
    _ raw: RawTheme, background: ThemeColor, foreground: ThemeColor
  ) -> ThemeDefinition.Terminal {
    var palette: [Int: ThemeColor] = [:]
    for (offset, name) in ansiNames.enumerated() {
      palette[offset] = raw.color("terminal.ansi\(name)", over: background)
      palette[offset + 8] = raw.color("terminal.ansiBright\(name)", over: background)
    }
    let terminalBackground = raw.color("terminal.background", over: background) ?? background
    return ThemeDefinition.Terminal(
      background: terminalBackground,
      foreground: raw.color("terminal.foreground", over: terminalBackground) ?? foreground,
      cursor: raw.color("terminalCursor.foreground", over: terminalBackground),
      cursorText: raw.color("terminalCursor.background", over: terminalBackground),
      selectionBackground: raw.color("terminal.selectionBackground", over: terminalBackground),
      selectionForeground: raw.color("terminal.selectionForeground", over: terminalBackground),
      palette: palette.compactMapValues { $0 })
  }

  // MARK: - Syntax

  private static func syntax(_ raw: RawTheme, background: ThemeColor) -> [ThemeDefinition
    .SyntaxRule]
  {
    raw.tokenColors.compactMap { rule in
      guard let settings = rule["settings"] as? [String: Any] else { return nil }
      let foreground = (settings["foreground"] as? String)
        .flatMap(ThemeColor.init(hex:))?.composited(over: background)
      // An empty fontStyle is meaningful: it clears bold or italic inherited from a parent scope.
      let fontStyle = settings["fontStyle"] as? String
      guard foreground != nil || fontStyle != nil else { return nil }
      guard let scopes = scopes(of: rule["scope"]) else { return nil }
      return ThemeDefinition.SyntaxRule(
        scopes: scopes, foreground: foreground, fontStyle: fontStyle)
    }
  }

  /// `scope` is a comma-separated string or an array; no scope means the theme's default.
  /// Any other shape is malformed and drops the rule rather than turning it into a default.
  /// VS Code would make a numeric or null scope global; dropping malformed rules is deliberate.
  private static func scopes(of value: Any?) -> [String]? {
    let parts: [String]
    switch value {
    case nil: return []
    case let string as String: parts = [string]
    case let array as [Any]:
      parts = array.compactMap { $0 as? String }
      if parts.isEmpty { return nil }
    default: return nil
    }
    return parts.flatMap { $0.split(separator: ",") }
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  // MARK: - Loading

  fileprivate struct RawTheme {
    var name: String?
    var type: String?
    var colors: [String: String] = [:]
    var tokenColors: [[String: Any]] = []

    /// The colour for `key`, drawn over `background` when it is translucent.
    func color(_ key: String, over background: ThemeColor? = nil) -> ThemeColor? {
      guard let color = colors[key].flatMap(ThemeColor.init(hex:)) else { return nil }
      return background.map(color.composited(over:)) ?? color
    }

    func appearance(
      declaredByUITheme uiTheme: ThemeDefinition.Appearance?, background: ThemeColor
    ) -> ThemeDefinition.Appearance {
      switch type?.lowercased() {
      case "dark", "hc", "hc-black": return .dark
      case "light", "hclight", "hc-light": return .light
      default: break
      }
      return uiTheme ?? (background.isDarkBackground ? .dark : .light)
    }
  }

  private static func load(
    _ url: URL, root: URL, depth: Int, visited: inout Set<String>, read: (URL) throws -> Data
  ) throws -> RawTheme {
    guard depth <= maxIncludeDepth else { throw ThemeError.includeDepthExceeded }
    guard visited.insert(url.standardizedFileURL.path).inserted else {
      throw ThemeError.includeCycle
    }

    let data: Data
    do {
      data = try read(url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile && depth == 0 {
      throw ThemeError.notFound
    } catch {
      throw ThemeError.unreadable
    }
    guard
      let object = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]),
      let json = object as? [String: Any]
    else { throw ThemeError.invalidJSON }
    if json["tokenColors"] is String { throw ThemeError.unsupportedTokenColors }

    var theme = RawTheme()
    if let include = json["include"] as? String {
      guard let parent = ThemeFiles.resolve(include, besides: url, within: root) else {
        throw ThemeError.includeOutsideRoot
      }
      theme = try load(parent, root: root, depth: depth + 1, visited: &visited, read: read)
    }
    theme.name = json["name"] as? String ?? theme.name
    theme.type = json["type"] as? String ?? theme.type
    if let colors = json["colors"] as? [String: Any] {
      for (key, value) in colors {
        if let string = value as? String { theme.colors[key] = string }
      }
    }
    theme.tokenColors += (json["tokenColors"] as? [[String: Any]]) ?? []
    return theme
  }
}
