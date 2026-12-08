import AppKit

/// Theme text colour for AppKit controls that cache the colour they were given.
public enum ThemeTextRole {
  case primary, secondary, tertiary, error

  @MainActor public var nsColor: NSColor {
    switch self {
    case .primary: NSColor(IbudoTheme.primaryText)
    case .secondary: NSColor(IbudoTheme.secondaryText)
    case .tertiary: NSColor(IbudoTheme.tertiaryText)
    case .error: IbudoTheme.nsError
    }
  }
}

public final class ThemeTextField: NSTextField, ThemeRefreshing {
  public var role: ThemeTextRole = .primary { didSet { refreshTheme() } }

  public func refreshTheme() { textColor = role.nsColor }
}

/// A button with no role keeps the system tint.
class ThemeTintedButton: NSButton, ThemeRefreshing {
  var role: ThemeTextRole? { didSet { refreshTheme() } }

  func refreshTheme() { contentTintColor = role?.nsColor }
}
