import Foundation

extension ThemeColor {
  /// This colour drawn over `background`, which is treated as opaque. The result is opaque.
  public func composited(over background: ThemeColor) -> ThemeColor {
    guard alpha < 255 else { return self }
    let opacity = Double(alpha) / 255
    func mix(_ foreground: UInt8, _ behind: UInt8) -> UInt8 {
      UInt8((Double(foreground) * opacity + Double(behind) * (1 - opacity)).rounded())
    }
    return ThemeColor(
      red: mix(red, background.red), green: mix(green, background.green),
      blue: mix(blue, background.blue))
  }

  /// WCAG relative luminance, 0 (black) ... 1 (white).
  public var luminance: Double {
    func linear(_ channel: UInt8) -> Double {
      let value = Double(channel) / 255
      return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  /// Backgrounds darker than this read better with light text (equal contrast against black and white).
  var isDarkBackground: Bool { luminance < 0.179 }
}
