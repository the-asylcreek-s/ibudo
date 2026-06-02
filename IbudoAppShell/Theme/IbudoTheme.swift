import AppKit
import SwiftUI

enum IbudoTheme {
  static let name = "Gruvbox"
  static let accentHex = "#458588"
  static let backgroundHex = "#282828"
  static let foregroundHex = "#EBDBB2"
  static let uiFontName = "Maple Mono"
  static let codeFontName = "Maple Mono"
  static let translucentSidebarEnabled = true
  static let contrastReference = 60
  static let backgroundOpacity = 0.72
  static let backgroundBlur = 20

  static let accent = Color(hex: accentHex)
  static let background = Color(hex: backgroundHex)
  static let foreground = Color(hex: foregroundHex)
  static let nsBackground = NSColor(hex: backgroundHex)
  static let nsForeground = NSColor(hex: foregroundHex)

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
