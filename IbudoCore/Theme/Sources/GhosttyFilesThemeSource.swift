import Foundation

/// Ghostty theme files, named by file name. Earlier directories shadow later ones.
public struct GhosttyFilesThemeSource: ThemeSource {
  public let id = ThemeSourceID.ghostty
  private let directories: [URL]

  public init(directories: [URL]) {
    self.directories = directories
  }

  public func list() async throws -> [ThemeSummary] {
    var seen: Set<String> = []
    var summaries: [ThemeSummary] = []
    for directory in directories {
      for name in ThemeFiles.fileNames(in: directory) where seen.insert(name).inserted {
        if let theme = try? definition(name: name, in: directory) {
          summaries.append(ThemeSummary(definition: theme, source: id))
        }
      }
    }
    return summaries
  }

  public func load(id name: String) async throws -> ThemeDefinition {
    guard ThemeFiles.isSafeID(name),
      let directory = directories.first(where: {
        ThemeFiles.exists($0.appendingPathComponent(name))
      })
    else { throw ThemeError.notFound }
    return try definition(name: name, in: directory)
  }

  private func definition(name: String, in directory: URL) throws -> ThemeDefinition {
    guard let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    else { throw ThemeError.unreadable }
    return try GhosttyThemeMapper.definition(
      id: id.qualify(name), name: name, from: GhosttyThemeParser.parse(text))
  }
}
