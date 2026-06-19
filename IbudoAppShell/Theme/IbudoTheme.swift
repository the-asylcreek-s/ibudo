import AppKit
import SwiftUI

enum IbudoTheme {
  static let name = "Gruvbox"
  static let backgroundHex = "#1d2021"
  static let foregroundHex = "#ebdbb2"
  static let selectionBackgroundHex = "#ebdbb2"
  static let selectionForegroundHex = "#1d2021"
  static let cursorColorHex = "#ebdbb2"
  static let cursorTextHex = "#1d2021"
  static let paletteHexByIndex = [
    "#1d2021",
    "#cc241d",
    "#98971a",
    "#d79921",
    "#458588",
    "#b16286",
    "#689d6a",
    "#a89984",
    "#928374",
    "#fb4934",
    "#b8bb26",
    "#fabd2f",
    "#83a598",
    "#d3869b",
    "#8ec07c",
    "#ebdbb2",
  ]
  static let accentHex = paletteHex(at: 4)
  static let selectedTextHex = paletteHex(at: 11)
  static let uiFontName = "Maple Mono"
  static let codeFontName = "Maple Mono"
  static let translucentSidebarEnabled = true
  static let contrastReference = 60
  static let backgroundOpacity = 0.35
  static let backgroundGlass = WindowGlassStyle.regular

  static let accent = Color(hex: accentHex)
  static let background = Color(hex: backgroundHex)
  static let foreground = Color(hex: foregroundHex)
  static let selectedText = Color(hex: selectedTextHex)
  static let nsBackground = NSColor(hex: backgroundHex)
  static let nsForeground = NSColor(hex: foregroundHex)
  static let nsBackgroundSurface = NSColor(hex: backgroundHex).withAlphaComponent(backgroundOpacity)

  static var backgroundSurface: Color {
    background.opacity(backgroundOpacity)
  }

  static func uiFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    font(named: uiFontName, size: size, weight: weight)
  }

  static func codeFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    font(named: codeFontName, size: size, weight: weight)
  }

  static func swiftUIFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    if NSFont(name: uiFontName, size: size) != nil {
      return .custom(uiFontName, size: size).weight(weight)
    }
    return .system(size: size, weight: weight, design: .monospaced)
  }

  static func paletteHex(at index: Int) -> String {
    paletteHexByIndex[index]
  }

  private static func font(named name: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
    if let font = NSFont(name: name, size: size) {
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
