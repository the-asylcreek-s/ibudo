import IbudoCore

extension TerminalConfigOverride {
  /// The colours a theme sets, as `#rrggbb` with alpha composited over the theme background.
  /// A missing field emits nothing, so Ghostty's own value stays.
  public static func themeOverrides(_ terminal: ThemeDefinition.Terminal) -> [TerminalConfigOverride] {
    let backdrop = terminal.background
    func hex(_ color: ThemeColor) -> String {
      // Without a theme background there is nothing to composite over; the alpha is dropped.
      var opaque = backdrop.map { color.composited(over: $0) } ?? color
      opaque.alpha = 255
      return opaque.hex
    }
    var overrides: [TerminalConfigOverride] = []
    if let color = terminal.background { overrides.append(.background(hex(color))) }
    if let color = terminal.foreground { overrides.append(.foreground(hex(color))) }
    if let color = terminal.cursor { overrides.append(.cursorColor(hex(color))) }
    if let color = terminal.cursorText { overrides.append(.cursorText(hex(color))) }
    if let color = terminal.selectionBackground {
      overrides.append(.selectionBackground(hex(color)))
    }
    if let color = terminal.selectionForeground {
      overrides.append(.selectionForeground(hex(color)))
    }
    for index in terminal.palette.keys.sorted() {
      overrides.append(.palette(index, hex(terminal.palette[index]!)))
    }
    return overrides
  }
}
