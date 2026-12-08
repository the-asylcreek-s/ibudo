import AppKit
import IbudoCore
import SwiftUI

/// Colour tokens read the active theme from `ThemeState`; fonts are still fixed.
public enum IbudoTheme {
  @MainActor private static var chrome: ThemeDefinition.Chrome { ThemeState.shared.theme.chrome }

  @MainActor static var backgroundHex: String { chrome.background.hex }
  @MainActor static var foregroundHex: String { chrome.foreground.hex }
  @MainActor static var accentHex: String { chrome.accent.hex }
  @MainActor static var selectedTextHex: String { chrome.selectedText.hex }
  public static let uiFontName = "Maple Mono"
  public static let codeFontName = "Maple Mono"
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

  public static func uiFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    font(named: uiFontName, size: size, weight: weight)
  }

  public static func codeFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    font(named: codeFontName, size: size, weight: weight)
  }

  public static func swiftUIFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    if NSFont(name: uiFontName, size: size) != nil {
      return .custom(uiFontName, size: size).weight(weight)
    }
    return .system(size: size, weight: weight, design: .monospaced)
  }

  @MainActor static func paletteHex(at index: Int) -> String {
    let color =
      ThemeState.shared.theme.terminal.palette[index]
      ?? ThemeDefinition.gruvboxDark.terminal.palette[index]
    return color?.hex ?? ThemeDefinition.gruvboxDark.chrome.foreground.hex
  }

  private static func font(named family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let descriptor = NSFontDescriptor(fontAttributes: [
      .family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight],
    ])
    if let font = NSFont(descriptor: descriptor, size: size) {
      return font
    }

    return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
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
