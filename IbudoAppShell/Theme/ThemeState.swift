import AppKit
import IbudoCore
import IbudoDiffRuntime
import Observation

/// The active theme. Every colour token reads from here, so `apply` swaps them all live.
@MainActor
@Observable
public final class ThemeState {
  public static let shared = ThemeState()

  public private(set) var theme: ThemeDefinition = .gruvboxDark
  /// Bumped when the theme's syntax or id changes. Syntax results captured under an older
  /// revision are stale and must be discarded.
  public private(set) var syntaxRevision = 0

  private init() {}

  public func apply(_ theme: ThemeDefinition) {
    guard self.theme != theme else { return }
    let syntaxChanged = self.theme.id != theme.id || self.theme.syntax != theme.syntax
    self.theme = theme
    if syntaxChanged {
      syntaxRevision += 1
      NativeSyntaxHighlighter.shared.setTheme(theme)
    }
    syncApplicationAppearance()
    AppAppearanceState.refreshNativeAppearance()
  }

  /// Keeps system controls (scrollers, menus, sheets) in the theme's light or dark variant.
  public func syncApplicationAppearance() {
    NSApp?.appearance = NSAppearance(named: theme.appearance == .dark ? .darkAqua : .aqua)
  }
}
