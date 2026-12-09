import Foundation

/// Where an installed theme came from, stored under `source` in its JSON file.
public struct InstalledThemeOrigin: Codable, Equatable, Sendable {
  public var kind: String
  /// `"namespace/name"` on Open VSX.
  public var extensionID: String
  public var version: String
  public var label: String
  /// Display only.
  public var license: String?

  public init(
    kind: String, extensionID: String, version: String, label: String, license: String?
  ) {
    self.kind = kind
    self.extensionID = extensionID
    self.version = version
    self.label = label
    self.license = license
  }

  private enum CodingKeys: String, CodingKey {
    case kind, version, label, license
    case extensionID = "extension"
  }

  /// The same theme from the same extension, whatever its version.
  func isSameTheme(as other: InstalledThemeOrigin) -> Bool {
    kind == other.kind && extensionID == other.extensionID && label == other.label
  }
}

public struct InstalledTheme: Equatable, Sendable {
  public var summary: ThemeSummary
  /// nil for a file the user wrote by hand.
  public var origin: InstalledThemeOrigin?
}

extension InstalledThemeSource {
  /// Saves `theme` as `<id>.json` and returns the local id; the theme to pick is `installed:<id>`.
  /// A file that came from the same extension theme is replaced. Any other file is left alone and
  /// the new theme takes the next free `-2`, `-3`, ... id.
  public func install(_ theme: ThemeDefinition, origin: InstalledThemeOrigin) throws -> String {
    var stored = theme
    let base = Self.localID(for: origin)
    var localID = base
    var attempt = 1
    while true {
      let url = directory.appendingPathComponent("\(localID).json")
      let existing = (try? Data(contentsOf: url)).flatMap { try? Self.parse($0).origin }
      if !ThemeFiles.exists(url) || existing?.isSameTheme(as: origin) == true { break }
      attempt += 1
      localID = "\(base)-\(attempt)"
    }
    stored.id = localID
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Self.encode(stored, origin: origin).write(
      to: directory.appendingPathComponent("\(localID).json"), options: .atomic)
    return localID
  }

  /// Deletes `<localID>.json`, the only file `install` writes. Throws `ThemeError.notFound` when
  /// there is no such theme.
  public func remove(localID: String) throws {
    let url = directory.appendingPathComponent("\(localID).json")
    guard ThemeFiles.isSafeID(localID), ThemeFiles.exists(url) else { throw ThemeError.notFound }
    try FileManager.default.removeItem(at: url)
  }

  public func installed() throws -> [InstalledTheme] {
    ThemeFiles.fileNames(in: directory).compactMap { fileName in
      guard fileName.hasSuffix(".json") else { return nil }
      let localID = String(fileName.dropLast(".json".count))
      guard let entry = try? stored(localID: localID) else { return nil }
      var theme = entry.theme
      theme.id = id.qualify(localID)
      return InstalledTheme(
        summary: ThemeSummary(definition: theme, source: id), origin: entry.origin)
    }
  }

  func stored(localID: String) throws -> (theme: ThemeDefinition, origin: InstalledThemeOrigin?) {
    let url = directory.appendingPathComponent("\(localID).json")
    guard ThemeFiles.isSafeID(localID), ThemeFiles.exists(url) else { throw ThemeError.notFound }
    guard let data = try? Data(contentsOf: url) else { throw ThemeError.unreadable }
    guard let entry = try? Self.parse(data) else { throw ThemeError.invalidJSON }
    return entry
  }

  private static func parse(_ data: Data) throws -> (
    theme: ThemeDefinition, origin: InstalledThemeOrigin?
  ) {
    struct Envelope: Decodable { var source: InstalledThemeOrigin? }
    return (
      try JSONDecoder().decode(ThemeDefinition.self, from: data),
      try? JSONDecoder().decode(Envelope.self, from: data).source
    )
  }

  /// `ThemeDefinition` JSON plus a top-level `source` object, which the plain loader ignores.
  private static func encode(
    _ theme: ThemeDefinition, origin: InstalledThemeOrigin
  ) throws -> Data {
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(theme))
    guard var json = object as? [String: Any] else { throw ThemeError.invalidJSON }
    json["source"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(origin))
    return try JSONSerialization.data(
      withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  /// `namespace.name.label-slug`, lower case, so it is one safe file name.
  static func localID(for origin: InstalledThemeOrigin) -> String {
    var slug = ""
    for character in origin.label.lowercased() {
      if character.isASCII && (character.isLetter || character.isNumber) {
        slug.append(character)
      } else if slug.last != "-" {
        slug.append("-")
      }
    }
    // Keeps the file name well under the 255-byte limit whatever the manifest label.
    slug = String(slug.prefix(100)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let prefix = origin.extensionID.lowercased().replacingOccurrences(of: "/", with: ".")
    return "\(prefix).\(slug.isEmpty ? "theme" : slug)"
  }
}
