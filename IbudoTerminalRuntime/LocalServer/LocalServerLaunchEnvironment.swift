import Foundation

enum LocalServerLaunchEnvironment {
  static func make(
    inherited: [String: String],
    initializedLanguage: String?,
    overrides: [String: String]
  ) -> [String: String] {
    var environment = inherited
    // The adapter's inherited snapshot predates Ghostty's macOS locale initialization.
    // Use the initialized LANG without changing explicit per-launch locale settings.
    if let initializedLanguage, !initializedLanguage.isEmpty {
      environment["LANG"] = initializedLanguage
    }
    environment.merge(overrides) { _, explicit in explicit }
    environment["TERM"] = "xterm-256color"
    environment["COLORTERM"] = "truecolor"
    environment["TERM_PROGRAM"] = "ghostty"
    return environment
  }
}
