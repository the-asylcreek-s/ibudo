import Foundation

extension ThemeDefinition {
  /// The bundled default; values match the colours Ibudo shipped before themes were selectable.
  public static let gruvboxDark: ThemeDefinition = {
    let hexes = [
      "#1d2021", "#cc241d", "#98971a", "#d79921", "#458588", "#b16286", "#689d6a", "#a89984",
      "#928374", "#fb4934", "#b8bb26", "#fabd2f", "#83a598", "#d3869b", "#8ec07c", "#ebdbb2",
    ]
    let palette = Dictionary(
      uniqueKeysWithValues: hexes.enumerated().map { ($0.offset, color($0.element)) })
    return ThemeDefinition(
      id: "gruvbox-dark",
      name: "Gruvbox Dark",
      appearance: .dark,
      chrome: Chrome(
        background: color("#1d2021"), foreground: color("#ebdbb2"), accent: palette[4]!,
        selectedText: palette[11]!, error: palette[9]!, warning: color("#fe8019"),
        success: palette[10]!),
      terminal: Terminal(
        background: color("#1d2021"), foreground: color("#ebdbb2"), cursor: color("#ebdbb2"),
        cursorText: color("#1d2021"), selectionBackground: color("#ebdbb2"),
        selectionForeground: color("#1d2021"), palette: palette))
  }()

  private static func color(_ hex: String) -> ThemeColor {
    ThemeColor(hex: hex)!
  }
}
