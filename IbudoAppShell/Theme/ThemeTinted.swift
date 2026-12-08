import AppKit

/// Theme text colour for AppKit controls that cache the colour they were given.
enum ThemeTextRole {
  case primary, secondary, tertiary, error

  @MainActor var nsColor: NSColor {
    switch self {
    case .primary: NSColor(IbudoTheme.primaryText)
    case .secondary: NSColor(IbudoTheme.secondaryText)
    case .tertiary: NSColor(IbudoTheme.tertiaryText)
    case .error: IbudoTheme.nsError
    }
  }
}

final class ThemeTextField: NSTextField, ThemeRefreshing {
  var role: ThemeTextRole = .primary { didSet { refreshTheme() } }

  func refreshTheme() { textColor = role.nsColor }
}

/// A button with no role keeps the system tint.
class ThemeTintedButton: NSButton, ThemeRefreshing {
  var role: ThemeTextRole? { didSet { refreshTheme() } }

  func refreshTheme() { contentTintColor = role?.nsColor }
}
