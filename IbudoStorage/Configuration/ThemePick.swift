/// A theme choice from the Settings list. It spans two keys (`appearance.theme_source` and
/// `appearance.theme`), so it is saved as one edit through `ConfigurationSourceEditor.setTheme`.
public enum ThemePick: Equatable, Sendable {
  /// Nothing picked: the user's Ghostty colours, else bundled Gruvbox Hard following macOS.
  case `default`
  /// A Ghostty theme by file name.
  case ghostty(String)
  /// A source-qualified id such as `installed:jdinhlife.gruvbox.gruvbox-light-hard`.
  case qualified(String)

  var assignments: (source: IbudoConfig.ThemeSource, theme: String?) {
    switch self {
    case .default: (.default, nil)
    case .ghostty(let name): (.ghostty, name)
    case .qualified(let id): (.vscode, id)
    }
  }
}
