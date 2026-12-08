import AppKit
import IbudoCore
import SwiftUI

extension Color {
  public init(_ color: ThemeColor) {
    self.init(
      .sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255,
      blue: Double(color.blue) / 255, opacity: Double(color.alpha) / 255)
  }
}

extension NSColor {
  public convenience init(_ color: ThemeColor) {
    self.init(
      srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
      blue: CGFloat(color.blue) / 255, alpha: CGFloat(color.alpha) / 255)
  }
}
