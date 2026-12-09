import AppKit
import Observation
import SwiftUI

/// The effective native appearance. Configuration and temporary previews use the same renderer.
@MainActor
@Observable
public final class AppAppearanceState {
  public static let shared = AppAppearanceState()
  /// Posted by every native refresh, for views outside the window content walk (toolbar items).
  public static let didChange = Notification.Name("IbudoAppearanceDidChange")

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
    Self.refreshNativeAppearance()
  }

  /// Pushes the current appearance into native AppKit surfaces, which do not participate in
  /// SwiftUI's observation tracking. Shared by every state that feeds native drawing.
  static func refreshNativeAppearance() {
    NotificationCenter.default.post(name: didChange, object: shared)
    WindowAppearanceController.refreshEffectiveAppearance()
    for window in NSApp?.windows ?? [] {
      if let contentView = window.contentView { refresh(view: contentView) }
    }
  }

  private static func refresh(view: NSView) {
    (view as? ThemeRefreshing)?.refreshTheme()
    view.needsDisplay = true
    for child in view.subviews { refresh(view: child) }
  }
}

/// A native view that bakes theme colours into its own state and must re-apply them on a theme change.
@MainActor
public protocol ThemeRefreshing: AnyObject {
  func refreshTheme()
}

/// Gives auxiliary Settings windows the same native background as workspace windows.
public struct SettingsWindowBackground: View {
  public init() {}

  public var body: some View {
    WindowGlassBackground().ignoresSafeArea()
  }
}
