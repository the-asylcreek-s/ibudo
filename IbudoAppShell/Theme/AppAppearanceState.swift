import AppKit
import Observation
import SwiftUI

/// The effective native appearance. Configuration and temporary previews use the same renderer.
@MainActor
@Observable
public final class AppAppearanceState {
  public static let shared = AppAppearanceState()
  static let didChange = Notification.Name("IbudoAppearanceDidChange")

  public private(set) var opacity = 0.5
  public private(set) var glass = "regular"

  private init() {}

  public func apply(opacity: Double, glass: String) {
    guard opacity.isFinite, (0...1).contains(opacity),
      ["off", "regular", "clear"].contains(glass),
      self.opacity != opacity || self.glass != glass
    else { return }
    self.opacity = opacity
    self.glass = glass
    NotificationCenter.default.post(name: Self.didChange, object: self)
    WindowAppearanceController.refreshEffectiveAppearance()
    // Native drawing views do not participate in SwiftUI's observation tracking.
    for window in NSApp?.windows ?? [] {
      if let contentView = window.contentView { invalidateDrawing(in: contentView) }
    }
  }

  private func invalidateDrawing(in view: NSView) {
    view.needsDisplay = true
    for child in view.subviews { invalidateDrawing(in: child) }
  }
}

/// Gives auxiliary Settings windows the same native background as workspace windows.
public struct SettingsWindowBackground: View {
  public init() {}

  public var body: some View {
    WindowGlassBackground().ignoresSafeArea()
  }
}
