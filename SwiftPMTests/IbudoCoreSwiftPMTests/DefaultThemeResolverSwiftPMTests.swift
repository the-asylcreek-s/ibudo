import Foundation
import IbudoCore
import IbudoWebAssets
import Testing

@Suite("DefaultThemeResolver")
struct DefaultThemeResolverSwiftPMTests {
  private func color(_ hex: String) -> ThemeColor { ThemeColor(hex: hex)! }

  private let defaults = ResolvedTerminalColors(
    background: ThemeColor(hex: "#000000")!, foreground: ThemeColor(hex: "#ffffff")!,
    palette: [1: ThemeColor(hex: "#cc0000")!])

  /// A Ghostty theme file named `gruvbox` plus the bundled themes.
  private func catalog(_ fixture: ThemeSourcesSwiftPMTests.Fixture) throws -> ThemeCatalog {
    let themes = try fixture.directory(
      "ghostty",
      files: ["gruvbox": "background = #1d2021\nforeground = #ebdbb2\npalette = 4=#83a598\n"])
    return ThemeCatalog(sources: [
      GhosttyFilesThemeSource(directories: [themes]),
      BundledThemeSource(directory: IbudoWebAssets.bundledThemesDirectory!),
    ])
  }

  private func resolve(
    picked: String? = nil, ghostty: ResolvedTerminalColors? = nil,
    system: ThemeDefinition.Appearance = .dark
  ) async throws -> ThemeResolution {
    let fixture = try ThemeSourcesSwiftPMTests.Fixture()
    let defaults = defaults
    return await DefaultThemeResolver.resolve(
      picked: picked, catalog: try catalog(fixture), ghostty: { ghostty },
      ghosttyDefaults: { defaults }, system: system)
  }

  @Test func aPickedThemeWinsAndWritesItsColours() async throws {
    let resolution = try await resolve(picked: "ghostty:gruvbox", ghostty: defaults)
    #expect(resolution.origin == .picked)
    #expect(resolution.theme.terminal.background == color("#1d2021"))
    #expect(resolution.writesTerminalOverrides)
    #expect(resolution.diagnostic == nil)
  }

  @Test func ghosttyColoursThatDifferAreUsedAndWriteNothing() async throws {
    var custom = defaults
    custom.background = color("#123456")
    custom.palette[4] = color("#0000ff")
    let resolution = try await resolve(ghostty: custom)
    #expect(resolution.origin == .ghosttyConfig)
    #expect(!resolution.writesTerminalOverrides)
    // The chrome still reads the Ghostty palette through `theme.terminal`.
    #expect(resolution.theme.terminal.palette[4] == color("#0000ff"))
    #expect(resolution.theme.terminal.background == color("#123456"))
  }

  @Test func aPaletteOnlyDifferenceCounts() async throws {
    var custom = defaults
    custom.palette[1] = color("#dd0000")
    #expect(try await resolve(ghostty: custom).origin == .ghosttyConfig)
  }

  @Test func ghosttyDefaultsFollowTheSystemAppearance() async throws {
    let dark = try await resolve(ghostty: defaults, system: .dark)
    #expect(dark.origin == .bundledDefault)
    #expect(dark.qualifiedID == "bundled:gruvbox-dark-hard")
    #expect(dark.theme.appearance == .dark)
    #expect(dark.writesTerminalOverrides)

    let light = try await resolve(ghostty: defaults, system: .light)
    #expect(light.qualifiedID == "bundled:gruvbox-light-hard")
    #expect(light.theme.appearance == .light)
  }

  @Test func noGhosttyConfigGivesTheBundledDefault() async throws {
    let resolution = try await resolve(ghostty: nil, system: .light)
    #expect(resolution.origin == .bundledDefault)
    #expect(resolution.qualifiedID == "bundled:gruvbox-light-hard")
  }

  @Test func aMissingPickFallsBackToTheChainWithADiagnostic() async throws {
    let resolution = try await resolve(picked: "ghostty:nope", ghostty: nil)
    #expect(resolution.origin == .bundledDefault)
    #expect(resolution.diagnostic?.contains("ghostty:nope") == true)
  }

  @Test func aMissingPickStillPrefersCustomGhosttyColours() async throws {
    var custom = defaults
    custom.foreground = color("#123456")
    let resolution = try await resolve(picked: "ghostty:nope", ghostty: custom)
    #expect(resolution.origin == .ghosttyConfig)
    #expect(resolution.diagnostic != nil)
  }

  @Test func resolvedColoursKeepOnlyTheSixteenAnsiEntriesAndHexCursors() throws {
    let colours = try #require(
      ResolvedTerminalColors(
        colors: ["background": "#000000", "foreground": "#ffffff", "cursor-color": "cell-foreground"],
        palette: ["0": "#111111", "15": "#eeeeee", "16": "#222222"]))
    #expect(colours.cursor == nil)
    #expect(colours.palette.keys.sorted() == [0, 15])
    #expect(ResolvedTerminalColors(colors: ["background": "#000000"], palette: [:]) == nil)
  }

  @Test func theListSummaryNamesWhereTheDefaultColoursComeFrom() async throws {
    var custom = defaults
    custom.background = color("#123456")
    #expect(
      DefaultThemeResolver.summary(for: try await resolve(ghostty: custom)) == "Your Ghostty colours")
    #expect(
      DefaultThemeResolver.summary(for: try await resolve(system: .light))
        == "Gruvbox Light Hard (follows macOS)")
    #expect(
      DefaultThemeResolver.summary(for: try await resolve(picked: "ghostty:gruvbox")) == "gruvbox")
  }

  @Test func preloadAndFinalizeMatchesResolveAcrossOrigins() async throws {
    let fixture = try ThemeSourcesSwiftPMTests.Fixture()
    let cat = try catalog(fixture)
    var custom = defaults
    custom.background = color("#123456")

    let cases: [(String?, ResolvedTerminalColors?, ThemeDefinition.Appearance)] = [
      ("ghostty:gruvbox", defaults, .dark),
      (nil, custom, .dark),
      (nil, defaults, .light),
      ("ghostty:missing", nil, .dark),
      ("ghostty:missing", custom, .dark),
    ]
    for (picked, ghostty, system) in cases {
      let direct = await DefaultThemeResolver.resolve(
        picked: picked, catalog: cat, ghostty: { ghostty },
        ghosttyDefaults: { defaults }, system: system)
      let preloaded = await DefaultThemeResolver.preload(
        picked: picked, catalog: cat, system: system)
      let finalized = DefaultThemeResolver.finalize(
        preloaded, ghostty: { ghostty }, ghosttyDefaults: { defaults })
      #expect(finalized == direct)
    }
  }
}
