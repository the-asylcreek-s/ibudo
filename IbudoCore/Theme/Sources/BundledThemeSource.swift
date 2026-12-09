import Foundation

/// VS Code colour themes shipped in the app, one `<id>.json` per theme.
public struct BundledThemeSource: ThemeSource {
  public let id = ThemeSourceID.bundled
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
    guard ThemeFiles.isSafeID(localID) else { throw ThemeError.notFound }
    return try VSCodeThemeMapper.definition(
      id: id.qualify(localID), fileURL: directory.appendingPathComponent("\(localID).json"),
      within: directory)
  }
}
