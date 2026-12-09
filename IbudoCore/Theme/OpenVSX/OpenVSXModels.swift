import Foundation

/// An Open VSX extension that contributes at least one colour theme.
public struct OpenVSXExtension: Identifiable, Sendable, Equatable {
  /// `"namespace/name"`.
  public var id: String { "\(namespace)/\(name)" }
  public var namespace: String
  public var name: String
  public var version: String
  public var displayName: String
  public var downloadCount: Int
  /// From the extension's detail record; display only.
  public var license: String?
  /// In manifest order.
  public var variants: [OpenVSXVariant]

  public init(
    namespace: String, name: String, version: String, displayName: String, downloadCount: Int,
    license: String?, variants: [OpenVSXVariant]
  ) {
    self.namespace = namespace
    self.name = name
    self.version = version
    self.displayName = displayName
    self.downloadCount = downloadCount
    self.license = license
    self.variants = variants
  }

  /// `namespace · displayName · licence · downloads`, with the licence left out when unknown.
  public var headerText: String {
    [namespace, displayName, license, Self.compactCount(downloadCount)]
      .compactMap { $0 }.joined(separator: " · ")
  }

  /// `999`, `1.2k`, `3.4M`: one decimal, no trailing `.0`, no locale.
  static func compactCount(_ count: Int) -> String {
    guard count >= 1000 else { return "\(max(count, 0))" }
    let (unit, suffix) = count < 999_950 ? (1000, "k") : (1_000_000, "M")
    let tenths = (count * 10 + unit / 2) / unit
    return tenths % 10 == 0 ? "\(tenths / 10)\(suffix)" : "\(tenths / 10).\(tenths % 10)\(suffix)"
  }
}

/// One theme an extension contributes. Copies its extension's fields so a row stands alone.
public struct OpenVSXVariant: Identifiable, Sendable, Equatable {
  /// `"namespace/name@version/path#label"`. Labels can repeat within a manifest and one file can be
  /// listed under two labels, so both are part of the id.
  public var id: String { "\(namespace)/\(extensionName)@\(version)/\(path)#\(label)" }
  public var namespace: String
  public var extensionName: String
  public var version: String
  public var displayName: String
  public var license: String?
  public var downloadCount: Int
  public var label: String
  /// From the manifest's `uiTheme`; nil when it declares none.
  public var appearance: ThemeDefinition.Appearance?
  /// The manifest's relative theme file path, e.g. `./themes/gruvbox-light-hard.json`.
  public var path: String

  public init(
    namespace: String, extensionName: String, version: String, displayName: String,
    license: String?, downloadCount: Int, label: String,
    appearance: ThemeDefinition.Appearance?, path: String
  ) {
    self.namespace = namespace
    self.extensionName = extensionName
    self.version = version
    self.displayName = displayName
    self.license = license
    self.downloadCount = downloadCount
    self.label = label
    self.appearance = appearance
    self.path = path
  }
}

public enum OpenVSXError: LocalizedError, Equatable, Sendable {
  case network
  case badStatus(Int)
  case tooLarge
  case invalidResponse
  case unsafePath
  /// An update found the extension without the installed theme.
  case themeGone

  public var errorDescription: String? {
    switch self {
    case .network: "Could not reach Open VSX."
    case .badStatus(let status): "Open VSX answered with status \(status)."
    case .tooLarge: "Open VSX sent a response that is too large."
    case .invalidResponse: "Open VSX sent a response that could not be read."
    case .unsafePath: "The theme refers to a file outside its extension."
    case .themeGone: "This theme is no longer in the extension."
    }
  }
}

// MARK: - Wire format. Everything but namespace, name and version is optional: the key set varies.

struct OpenVSXSearchResponse: Decodable {
  struct Item: Decodable {
    var namespace: String
    var name: String
    var version: String
    var displayName: String?
    var downloadCount: Int?
  }
  var extensions: [Item]
}

struct OpenVSXDetail: Decodable {
  var license: String?
  var downloadCount: Int?
}

struct OpenVSXManifest: Decodable {
  struct Theme: Decodable {
    var label: String?
    var uiTheme: String?
    var path: String?
  }
  struct Contributes: Decodable {
    var themes: [Theme]?
  }
  var contributes: Contributes?
}
