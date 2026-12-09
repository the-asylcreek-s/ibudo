import Foundation
import IbudoCore
import IbudoWebAssets
import Testing

@Suite("ThemeSources")
struct ThemeSourcesSwiftPMTests {
  /// A temp directory with the given files, removed when the test's `Fixture` goes away.
  final class Fixture {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("theme-sources-\(UUID().uuidString)", isDirectory: true)

    init() throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func directory(_ name: String, files: [String: String]) throws -> URL {
      let directory = root.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for (fileName, text) in files {
        try text.write(
          to: directory.appendingPathComponent(fileName), atomically: true, encoding: .utf8)
      }
      return directory
    }
  }

  private func ghosttyFile(background: String, foreground: String = "#ffffff") -> String {
    "background = \(background)\nforeground = \(foreground)\npalette = 4=#0000ff\n"
  }

  private func installedJSON(name: String) throws -> String {
    var theme = ThemeDefinition.gruvboxDark
    theme.name = name
    return String(decoding: try JSONEncoder().encode(theme), as: UTF8.self)
  }

  @Test
  func bundledSourceListsAndLoadsGruvboxHard() async throws {
    let source = BundledThemeSource(directory: try #require(IbudoWebAssets.bundledThemesDirectory))
    let summaries = try await source.list()
    #expect(
      summaries.map(\.id) == ["bundled:gruvbox-dark-hard", "bundled:gruvbox-light-hard"])
    #expect(summaries.map(\.appearance) == [.dark, .light])
    #expect(summaries.allSatisfy { $0.source == .bundled })
    let theme = try await source.load(id: "gruvbox-light-hard")
    #expect(theme.id == "bundled:gruvbox-light-hard")
    await #expect(throws: ThemeError.notFound) { try await source.load(id: "missing") }
    await #expect(throws: ThemeError.notFound) { try await source.load(id: "../gruvbox-dark-hard") }
  }

  @Test
  func ghosttySourceEarlierDirectoryShadowsLater() async throws {
    let fixture = try Fixture()
    let user = try fixture.directory(
      "user",
      files: [
        "Shared": ghosttyFile(background: "#111111"),
        "Only User": ghosttyFile(background: "#222222"),
      ])
    let builtIn = try fixture.directory(
      "builtin",
      files: [
        "Shared": ghosttyFile(background: "#ffffff"),
        "Only Built-in": ghosttyFile(background: "#333333"),
      ])
    let source = GhosttyFilesThemeSource(directories: [user, builtIn])

    let summaries = try await source.list()
    #expect(
      Set(summaries.map(\.id)) == ["ghostty:Shared", "ghostty:Only User", "ghostty:Only Built-in"])
    #expect(summaries.count == 3)
    let shared = try await source.load(id: "Shared")
    #expect(shared.id == "ghostty:Shared")
    #expect(shared.chrome.background.hex == "#111111")
    #expect(try await source.load(id: "Only Built-in").chrome.background.hex == "#333333")
    await #expect(throws: ThemeError.notFound) { try await source.load(id: "Nope") }
  }

  @Test
  func ghosttySourceLoadSkipsADirectoryNamedLikeALaterTheme() async throws {
    let fixture = try Fixture()
    let user = try fixture.directory("user", files: [:])
    try FileManager.default.createDirectory(
      at: user.appendingPathComponent("Shared", isDirectory: true),
      withIntermediateDirectories: true)
    let builtIn = try fixture.directory(
      "builtin", files: ["Shared": ghosttyFile(background: "#333333")])
    let source = GhosttyFilesThemeSource(directories: [user, builtIn])

    #expect(try await source.load(id: "Shared").chrome.background.hex == "#333333")
  }

  @Test
  func ghosttySourceSkipsBrokenFilesInListButLoadThrows() async throws {
    let fixture = try Fixture()
    let directory = try fixture.directory(
      "themes", files: ["Good": ghosttyFile(background: "#111111"), "Broken": "font-size = 12"])
    let source = GhosttyFilesThemeSource(directories: [directory])
    #expect(try await source.list().map(\.id) == ["ghostty:Good"])
    await #expect(throws: ThemeError.missingRequiredColor("background")) {
      try await source.load(id: "Broken")
    }
  }

  @Test
  func installedSourceReadsThemeDefinitionJSON() async throws {
    let fixture = try Fixture()
    let directory = try fixture.directory(
      "installed", files: ["mine.json": try installedJSON(name: "Mine"), "bad.json": "{"])
    let source = InstalledThemeSource(directory: directory)
    let summaries = try await source.list()
    #expect(summaries.map(\.id) == ["installed:mine"])
    #expect(summaries.first?.name == "Mine")
    #expect(try await source.load(id: "mine").id == "installed:mine")
    await #expect(throws: ThemeError.invalidJSON) { try await source.load(id: "bad") }
    await #expect(throws: ThemeError.notFound) { try await source.load(id: "absent") }
  }

  @Test
  func missingDirectoryListsNothing() async throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    #expect(try await InstalledThemeSource(directory: missing).list().isEmpty)
    #expect(try await GhosttyFilesThemeSource(directories: [missing]).list().isEmpty)
  }

  @Test
  func catalogLoadsQualifiedIDs() async throws {
    let fixture = try Fixture()
    let ghostty = try fixture.directory(
      "ghostty", files: ["Same": ghosttyFile(background: "#111111")])
    let installed = try fixture.directory(
      "installed", files: ["Same.json": try installedJSON(name: "Installed Same")])
    let catalog = ThemeCatalog(sources: [
      GhosttyFilesThemeSource(directories: [ghostty]),
      InstalledThemeSource(directory: installed),
    ])
    #expect(try await catalog.load(qualified: "ghostty:Same").id == "ghostty:Same")
    #expect(try await catalog.load(qualified: "installed:Same").name == "Installed Same")
    await #expect(throws: ThemeError.notFound) { try await catalog.load(qualified: "bundled:Same") }
    await #expect(throws: ThemeError.notFound) {
      try await catalog.load(qualified: "ghostty:Missing")
    }
  }

  @Test
  func catalogSearchesBareNamesInstalledThenGhosttyThenBundled() async throws {
    let fixture = try Fixture()
    let ghostty = try fixture.directory(
      "ghostty",
      files: [
        "Same": ghosttyFile(background: "#111111"),
        "gruvbox-dark-hard": ghosttyFile(background: "#222222"),
        "Ghostty Only": ghosttyFile(background: "#333333"),
      ])
    let installed = try fixture.directory(
      "installed", files: ["Same.json": try installedJSON(name: "Installed Same")])
    let bundled = try #require(IbudoWebAssets.bundledThemesDirectory)
    // Deliberately not in lookup order: the catalog's own order must win.
    let catalog = ThemeCatalog(sources: [
      BundledThemeSource(directory: bundled),
      GhosttyFilesThemeSource(directories: [ghostty]),
      InstalledThemeSource(directory: installed),
    ])
    #expect(try await catalog.load(qualified: "Same").id == "installed:Same")
    #expect(try await catalog.load(qualified: "Ghostty Only").id == "ghostty:Ghostty Only")
    #expect(
      try await catalog.load(qualified: "gruvbox-dark-hard").id == "ghostty:gruvbox-dark-hard")
    #expect(
      try await catalog.load(qualified: "gruvbox-light-hard").id == "bundled:gruvbox-light-hard")
    await #expect(throws: ThemeError.notFound) { try await catalog.load(qualified: "nothing") }
  }

  @Test
  func catalogListReportsFailingSourcesWithoutDroppingOthers() async throws {
    struct Failing: ThemeSource {
      let id = ThemeSourceID.openVSX
      func list() async throws -> [ThemeSummary] { throw ThemeError.unreadable }
      func load(id: String) async throws -> ThemeDefinition { throw ThemeError.notFound }
    }
    let bundled = try #require(IbudoWebAssets.bundledThemesDirectory)
    let catalog = ThemeCatalog(sources: [Failing(), BundledThemeSource(directory: bundled)])
    let result = await catalog.list()
    #expect(result.summaries.count == 2)
    #expect(result.failures == [.openVSX: .unreadable])
  }

  @Test func aSummarysSwatchIsBackgroundForegroundThenAnsiZeroToSeven() async throws {
    let fixture = try Fixture()
    let palette = (0..<16).map { "palette = \($0)=#0000\(String(format: "%02x", $0))" }
      .joined(separator: "\n")
    let themes = try fixture.directory(
      "ghostty",
      files: [
        "full": "background = #101010\nforeground = #f0f0f0\n\(palette)\n",
        "partial": "background = #101010\nforeground = #f0f0f0\npalette = 1=#aa0000\npalette = 9=#ff0000\n",
      ])
    let summaries = try await GhosttyFilesThemeSource(directories: [themes]).list()

    let full = try #require(summaries.first { $0.name == "full" }?.swatch)
    #expect(full.count == 10)
    #expect(full[0] == ThemeColor(hex: "#101010"))
    #expect(full[1] == ThemeColor(hex: "#f0f0f0"))
    #expect(full[2...] == (0..<8).map { ThemeColor(hex: "#0000\(String(format: "%02x", $0))")! }[...])
    // Only the indices the theme defines, and none above 7.
    let partial = try #require(summaries.first { $0.name == "partial" }?.swatch)
    #expect(partial == [ThemeColor(hex: "#101010")!, ThemeColor(hex: "#f0f0f0")!, ThemeColor(hex: "#aa0000")!])
  }
}
