import AppKit
import IbudoCore
import SwiftUI

/// Colour tokens read the active theme from `ThemeState`; font tokens live in `IbudoTheme+Fonts`.
public enum IbudoTheme {
  @MainActor private static var chrome: ThemeDefinition.Chrome { ThemeState.shared.theme.chrome }

  @MainActor static var backgroundHex: String { chrome.background.hex }
  @MainActor static var foregroundHex: String { chrome.foreground.hex }
  @MainActor static var accentHex: String { chrome.accent.hex }
  @MainActor static var warningHex: String { chrome.warning.hex }
  @MainActor static var errorHex: String { chrome.error.hex }
  @MainActor static var successHex: String { chrome.success.hex }
  @MainActor static var selectedTextHex: String { chrome.selectedText.hex }
  static let translucentSidebarEnabled = true
  static let contrastReference = 60
  @MainActor static var backgroundOpacity: Double { AppAppearanceState.shared.opacity }
  @MainActor static var backgroundGlass: WindowGlassStyle {
    switch AppAppearanceState.shared.glass {
    case "off": .off
    case "clear": .clear
    default: .regular
    }
  }

  @MainActor public static var accent: Color { Color(chrome.accent) }
  @MainActor public static var background: Color { Color(chrome.background) }
  @MainActor public static var foreground: Color { Color(chrome.foreground) }
  @MainActor public static var selectedText: Color { Color(chrome.selectedText) }
  @MainActor public static var error: Color { Color(chrome.error) }
  @MainActor public static var warning: Color { Color(chrome.warning) }
  @MainActor public static var success: Color { Color(chrome.success) }
  @MainActor public static var nsBackground: NSColor { NSColor(chrome.background) }
  @MainActor public static var nsForeground: NSColor { NSColor(chrome.foreground) }
  @MainActor public static var nsAccent: NSColor { NSColor(chrome.accent) }
  @MainActor public static var nsError: NSColor { NSColor(chrome.error) }
  @MainActor public static var primaryText: Color { foreground.opacity(0.90) }
  @MainActor public static var secondaryText: Color { foreground.opacity(0.62) }
  @MainActor public static var tertiaryText: Color { foreground.opacity(0.40) }
  @MainActor static var nsBackgroundSurface: NSColor {
    nsBackground.withAlphaComponent(backgroundOpacity)
  }

  @MainActor static var backgroundSurface: Color {
    background.opacity(backgroundOpacity)
  }

  /// The 16 ANSI entries, built once per palette instead of on every row that draws one.
  private struct AnsiPalette {
    let source: [Int: ThemeColor]
    let hexes: [String]
    let colors: [Color]
    let nsColors: [NSColor]
  }

  @MainActor private static var ansiPalette: AnsiPalette?

  @MainActor private static func ansi() -> AnsiPalette {
    let source = ThemeState.shared.theme.terminal.palette
    if let ansiPalette, ansiPalette.source == source { return ansiPalette }
    let hexes = (0..<16).map { uncachedPaletteHex(at: $0, palette: source) }
    let built = AnsiPalette(
      source: source, hexes: hexes, colors: hexes.map { Color(hex: $0) },
      nsColors: hexes.map { NSColor(hex: $0) })
    ansiPalette = built
    return built
  }

  private static func uncachedPaletteHex(at index: Int, palette: [Int: ThemeColor]) -> String {
    let color = palette[index] ?? ThemeDefinition.gruvboxDark.terminal.palette[index]
    return color?.hex ?? ThemeDefinition.gruvboxDark.chrome.foreground.hex
  }

  @MainActor static func paletteHex(at index: Int) -> String {
    guard (0..<16).contains(index) else {
      return uncachedPaletteHex(at: index, palette: ThemeState.shared.theme.terminal.palette)
    }
    return ansi().hexes[index]
  }

  @MainActor static func paletteColor(at index: Int) -> Color {
    guard (0..<16).contains(index) else { return Color(hex: paletteHex(at: index)) }
    return ansi().colors[index]
  }

  @MainActor static func nsPaletteColor(at index: Int) -> NSColor {
    guard (0..<16).contains(index) else { return NSColor(hex: paletteHex(at: index)) }
    return ansi().nsColors[index]
  }
}

extension Color {
  init(hex: String) {
    let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let scanner = Scanner(string: value)
    var rgb: UInt64 = 0
    scanner.scanHexInt64(&rgb)

    let red = Double((rgb >> 16) & 0xFF) / 255.0
    let green = Double((rgb >> 8) & 0xFF) / 255.0
    let blue = Double(rgb & 0xFF) / 255.0

    self.init(red: red, green: green, blue: blue)
  }
}

extension NSColor {
  convenience init(hex: String) {
    let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let scanner = Scanner(string: value)
    var rgb: UInt64 = 0
    scanner.scanHexInt64(&rgb)

    let red = CGFloat((rgb >> 16) & 0xFF) / 255.0
    let green = CGFloat((rgb >> 8) & 0xFF) / 255.0
    let blue = CGFloat(rgb & 0xFF) / 255.0

    self.init(srgbRed: red, green: green, blue: blue, alpha: 1.0)
  }
}
