import AppKit
import IbudoCore
import Observation

/// The active theme. Every colour token reads from here, so `apply` swaps them all live.
@MainActor
@Observable
public final class ThemeState {
  public static let shared = ThemeState()

  public private(set) var theme: ThemeDefinition = .gruvboxDark

  private init() {}

  public func apply(_ theme: ThemeDefinition) {
    guard self.theme != theme else { return }
    self.theme = theme
    syncApplicationAppearance()
    AppAppearanceState.refreshNativeAppearance()
  }

  /// Keeps system controls (scrollers, menus, sheets) in the theme's light or dark variant.
  public func syncApplicationAppearance() {
    NSApp?.appearance = NSAppearance(named: theme.appearance == .dark ? .darkAqua : .aqua)
  }
}
