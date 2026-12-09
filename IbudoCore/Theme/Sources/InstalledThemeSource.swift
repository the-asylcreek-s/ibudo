import Foundation

/// Themes the user installed: `ThemeDefinition` JSON, one `<id>.json` per theme.
public struct InstalledThemeSource: ThemeSource {
  public let id = ThemeSourceID.installed
  let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  public func list() async throws -> [ThemeSummary] {
    try installed().map(\.summary)
  }

  public func load(id localID: String) async throws -> ThemeDefinition {
    var theme = try stored(localID: localID).theme
    theme.id = id.qualify(localID)
    return theme
  }
}
