import Foundation

extension ThemeDefinition {
  /// This theme as the VS Code / TextMate theme JSON Shiki loads. Colours are `#rrggbb`: any alpha is
  /// composited over the editor background. A theme without syntax rules falls back to rules derived
  /// from its terminal palette. The name is fixed: Shiki looks themes up by name, and a third-party
  /// name such as `none` would select Shiki's colourless built-in theme.
  public func textMateThemeJSON() throws -> String {
    func hex(_ color: ThemeColor) -> String {
      let opaque = color.composited(over: chrome.background)
      return String(format: "#%02x%02x%02x", opaque.red, opaque.green, opaque.blue)
    }
    let rules =
      syntax.isEmpty
      ? GhosttyThemeMapper.syntaxRules(
        foreground: terminal.foreground ?? chrome.foreground, palette: terminal.palette)
      : syntax
    let tokenColors: [[String: Any]] = rules.map { rule in
      var settings: [String: String] = [:]
      if let foreground = rule.foreground { settings["foreground"] = hex(foreground) }
      if let fontStyle = rule.fontStyle { settings["fontStyle"] = fontStyle }
      var entry: [String: Any] = ["settings": settings]
      if !rule.scopes.isEmpty { entry["scope"] = rule.scopes }
      return entry
    }
    let theme: [String: Any] = [
      "name": "ibudo",
      "type": appearance.rawValue,
      "colors": [
        "editor.foreground": hex(chrome.foreground),
        "editor.background": hex(chrome.background),
      ],
      "tokenColors": tokenColors,
    ]
    let data = try JSONSerialization.data(withJSONObject: theme, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }
}
