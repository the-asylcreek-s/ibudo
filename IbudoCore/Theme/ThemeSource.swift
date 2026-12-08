import Foundation

public enum ThemeSourceID: String, Sendable, CaseIterable {
  case bundled
  case ghostty
  case ghosttyConfig = "ghostty-config"
  case installed
  case openVSX = "openvsx"

  /// `"ghostty:Gruvbox Dark Hard"`: how a theme is named outside its source.
  public func qualify(_ localID: String) -> String { "\(rawValue):\(localID)" }
}

public enum ThemeError: Error, Equatable, Sendable {
  case notFound
  case unreadable
  case invalidJSON
  case missingRequiredColor(String)
  case includeCycle
  case includeDepthExceeded
  case unsupportedTokenColors
}

public struct ThemeSummary: Hashable, Sendable, Identifiable {
  /// Source-qualified, e.g. `"ghostty:Gruvbox Dark Hard"`.
  public var id: String
  public var name: String
  public var appearance: ThemeDefinition.Appearance
  public var source: ThemeSourceID
  /// nil when computing it would mean loading the whole theme.
  public var swatch: [ThemeColor]?

  public init(
    id: String, name: String, appearance: ThemeDefinition.Appearance, source: ThemeSourceID,
    swatch: [ThemeColor]? = nil
  ) {
    self.id = id
    self.name = name
    self.appearance = appearance
    self.source = source
    self.swatch = swatch
  }

  /// For sources that already hold the whole definition; `definition.id` must be source-qualified.
  init(definition: ThemeDefinition, source: ThemeSourceID) {
    self.init(
      id: definition.id, name: definition.name, appearance: definition.appearance,
      source: source,
      swatch: [
        definition.chrome.background, definition.chrome.foreground, definition.chrome.accent,
        definition.chrome.error, definition.chrome.success,
      ])
  }
}

public protocol ThemeSource: Sendable {
  var id: ThemeSourceID { get }
  func list() async throws -> [ThemeSummary]
  /// `id` is local to the source. The returned definition's `id` is source-qualified.
  func load(id: String) async throws -> ThemeDefinition
}

/// Chrome colours for themes that do not define them. Mid-luminance, so they read on dark and light.
enum ThemeFallback {
  static let accent = ThemeColor(red: 0x45, green: 0x85, blue: 0x88)
  static let error = ThemeColor(red: 0xcc, green: 0x24, blue: 0x1d)
  static let warning = ThemeColor(red: 0xd7, green: 0x99, blue: 0x21)
  static let success = ThemeColor(red: 0x98, green: 0x97, blue: 0x1a)
}

/// Helpers for sources that map a local id to a file name in a directory.
enum ThemeFiles {
  /// An id must name a file directly inside the directory.
  static func isSafeID(_ id: String) -> Bool {
    !id.isEmpty && id != "." && id != ".." && !id.contains("/")
  }

  /// Non-hidden, non-directory entries. A missing directory has none.
  static func fileNames(in directory: URL) -> [String] {
    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])) ?? []
    return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true }
      .map(\.lastPathComponent)
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  /// Directories are not theme files, matching what `list` skips.
  static func exists(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }
}
