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
  /// Bumped when the highlighter's colours change. Syntax results captured under an older
  /// revision are stale and must be discarded.
  public private(set) var syntaxRevision = 0

  /// Whether the terminal gets this theme's colours. False for the user's own Ghostty colours,
  /// which stay in effect untouched while `theme.terminal` still feeds the chrome.
  public private(set) var writesTerminalOverrides = false

  private init() {}

  public func apply(_ theme: ThemeDefinition, writesTerminalOverrides: Bool = true) {
    self.writesTerminalOverrides = writesTerminalOverrides
    guard self.theme != theme else { return }
    // The encoded theme also depends on the palette, background and appearance, not just `syntax`.
    let syntaxChanged = (try? self.theme.textMateThemeJSON()) != (try? theme.textMateThemeJSON())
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
