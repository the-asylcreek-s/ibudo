import Foundation

/// Themes the user installed: `ThemeDefinition` JSON, one `<id>.json` per theme. Read-only here.
public struct InstalledThemeSource: ThemeSource {
  public let id = ThemeSourceID.installed
  private let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  public func list() async throws -> [ThemeSummary] {
    ThemeFiles.fileNames(in: directory).compactMap { fileName in
      guard fileName.hasSuffix(".json") else { return nil }
      let localID = String(fileName.dropLast(".json".count))
      return (try? definition(localID: localID)).map {
        ThemeSummary(definition: $0, source: id)
      }
    }
  }

  public func load(id localID: String) async throws -> ThemeDefinition {
    try definition(localID: localID)
  }

  private func definition(localID: String) throws -> ThemeDefinition {
    let url = directory.appendingPathComponent("\(localID).json")
    guard ThemeFiles.isSafeID(localID), ThemeFiles.exists(url) else { throw ThemeError.notFound }
    guard let data = try? Data(contentsOf: url) else { throw ThemeError.unreadable }
    guard var theme = try? JSONDecoder().decode(ThemeDefinition.self, from: data) else {
      throw ThemeError.invalidJSON
    }
    theme.id = id.qualify(localID)
    return theme
  }
}
