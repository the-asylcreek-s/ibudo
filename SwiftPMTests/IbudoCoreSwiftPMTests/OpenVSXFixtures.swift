import Foundation
import IbudoCore
import IbudoWebAssets
import Testing

/// Responses recorded from open-vsx.org on 9 Dec 2026, trimmed to the fields the client reads
/// (marked below), plus synthetic ones (marked synthetic).
enum OpenVSXFixtures {
  static let api = "https://open-vsx.org/api/"
  static let unpkg = "https://open-vsx.org/vscode/unpkg/"

  static func searchURL(_ query: String, size: Int) -> String {
    "\(api)-/search?query=\(query)&category=Themes&size=\(size)"
  }

  static func detailURL(_ namespace: String, _ name: String, _ version: String) -> String {
    "\(api)\(namespace)/\(name)/\(version)"
  }

  static func fileURL(
    _ namespace: String, _ name: String, _ version: String, _ path: String
  ) -> String {
    "\(unpkg)\(namespace)/\(name)/\(version)/extension/\(path)"
  }

  static func manifestURL(_ namespace: String, _ name: String, _ version: String) -> String {
    fileURL(namespace, name, version, "package.json")
  }

  /// `GET /api/-/search?query=gruvbox&category=Themes&size=5`, trimmed to three of the five hits.
  /// The second hit drops optional keys on purpose, as live items do. The third is synthetic: an
  /// icon pack that appears in the Themes category.
  static let search = """
    {"offset":0,"totalSize":35,"extensions":[
     {"averageRating":5.0,"deprecated":false,"description":"Gruvbox Theme",
      "displayName":"Gruvbox Theme","downloadCount":280240,"name":"gruvbox",
      "namespace":"jdinhlife","reviewCount":6,"timestamp":"2026-11-05T12:54:18.204686Z",
      "url":"https://open-vsx.org/api/jdinhlife/gruvbox","verified":true,"version":"1.29.2"},
     {"name":"github-purple-cursor","namespace":"CGoodwin90","version":"0.0.1"},
     {"name":"catppuccin-vsc-icons","namespace":"Catppuccin","version":"1.26.0",
      "displayName":"Catppuccin Icons for VSCode","downloadCount":1000}]}
    """

  /// `GET /api/jdinhlife/gruvbox/1.29.2`, trimmed to `license` and `downloadCount`.
  static let gruvboxDetail = #"{"license":"MIT","downloadCount":280240}"#

  /// `GET …/jdinhlife/gruvbox/1.29.2/extension/package.json`, trimmed to `contributes.themes`.
  static let gruvboxManifest = """
    {"name":"gruvbox","publisher":"jdinhlife","version":"1.29.2","contributes":{"themes":[
     {"label":"Gruvbox Dark Medium","uiTheme":"vs-dark","path":"./themes/gruvbox-dark-medium.json"},
     {"label":"Gruvbox Dark Hard","uiTheme":"vs-dark","path":"./themes/gruvbox-dark-hard.json"},
     {"label":"Gruvbox Dark Soft","uiTheme":"vs-dark","path":"./themes/gruvbox-dark-soft.json"},
     {"label":"Gruvbox Light Medium","uiTheme":"vs","path":"./themes/gruvbox-light-medium.json"},
     {"label":"Gruvbox Light Hard","uiTheme":"vs","path":"./themes/gruvbox-light-hard.json"},
     {"label":"Gruvbox Light Soft","uiTheme":"vs","path":"./themes/gruvbox-light-soft.json"}]}}
    """

  /// `…/CGoodwin90/github-purple-cursor/0.0.1/extension/package.json`, trimmed: a path with a space.
  static let purpleManifest = """
    {"name":"github-purple-cursor","publisher":"CGoodwin90","version":"0.0.1","contributes":{"themes":[
     {"label":"Github Purple (Cursor)","uiTheme":"vs-dark","path":"./themes/Purple Github-color-theme.json"}]}}
    """

  /// `…/Catppuccin/catppuccin-vsc-icons/1.26.0/extension/package.json`, trimmed: icon themes only,
  /// so `contributes.themes` is absent.
  static let iconsManifest = """
    {"name":"catppuccin-vsc-icons","publisher":"Catppuccin","version":"1.26.0","contributes":{
     "iconThemes":[{"id":"catppuccin-mocha","label":"Catppuccin Mocha","path":"./dist/mocha/theme.json"}]}}
    """

  /// A search response for synthetic hits.
  static func searchResponse(_ hits: [(namespace: String, name: String, version: String)]) -> String
  {
    let items = hits.map {
      #"{"namespace":"\#($0.namespace)","name":"\#($0.name)","version":"\#($0.version)"}"#
    }
    return #"{"offset":0,"totalSize":\#(hits.count),"extensions":[\#(items.joined(separator: ","))]}"#
  }

  /// Synthetic: a manifest with the given theme entries.
  static func manifest(_ themes: [(label: String, uiTheme: String, path: String)]) -> String {
    let entries = themes.map {
      #"{"label":"\#($0.label)","uiTheme":"\#($0.uiTheme)","path":"\#($0.path)"}"#
    }
    return #"{"contributes":{"themes":[\#(entries.joined(separator: ","))]}}"#
  }

  /// The live `themes/gruvbox-light-hard.json` (30,116 bytes), byte-identical by sha256 to the
  /// bundled copy.
  static func gruvboxLightHardTheme() throws -> Data {
    let directory = try #require(IbudoWebAssets.bundledThemesDirectory)
    return try Data(contentsOf: directory.appendingPathComponent("gruvbox-light-hard.json"))
  }

  /// A variant for `fetchTheme` and `install` tests, with a caller-chosen path.
  static func variant(
    path: String, label: String = "Test Theme", version: String = "1.0.0",
    appearance: ThemeDefinition.Appearance? = .dark
  ) -> OpenVSXVariant {
    OpenVSXVariant(
      namespace: "acme", extensionName: "tint", version: version, displayName: "Tint",
      license: "MIT", downloadCount: 1, label: label, appearance: appearance, path: path)
  }

  /// A minimal theme file.
  static func themeFile(
    background: String = "#101010", include: String? = nil, extra: String = ""
  ) -> String {
    let includeKey = include.map { #""include": "\#($0)","# } ?? ""
    return """
      {\(includeKey) "colors": {"editor.background": "\(background)", "editor.foreground": "#eeeeee"\(extra)}}
      """
  }
}
