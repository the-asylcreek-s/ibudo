import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("IbudoConfigLoader")
struct IbudoConfigLoaderSwiftPMTests {
  @Test
  func loadsDefaultConfigWhenFileIsMissing() {
    let result = IbudoConfigLoader().loadConfig(
      from: URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).toml"))

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func removedKeysInExistingFilesAreIgnored() throws {
    let url = try writeConfig(
      """
      [browser]
      default_search_engine = "google"

      [terminal.profile.per_pane]
      enabled = false

      [session]
      restore_composer_draft = "never"

      [storage]
      composer_sent_limit = 10
      recent_locations_limit = 20
      github_cache_ttl_minutes = 30

      [notifications]
      keep_recent = 40
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
    #expect(result.config.browser.defaultSearchEngine == .google)
    #expect(result.config.storage.githubCacheTTLMinutes == 30)
    for removed in [
      "terminal.profile.per_pane.enabled", "session.restore_composer_draft",
      "storage.composer_sent_limit", "storage.recent_locations_limit", "notifications.keep_recent",
    ] {
      #expect(!result.sourcePresence.contains(removed))
    }
    #expect(result.sourcePresence.contains("storage.github_cache_ttl_minutes"))
  }

  @Test
  func loadsGoogleAsDefaultSearchEngine() throws {
    let url = try writeConfig(
      """
      [browser]
      default_search_engine = "google"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.browser.defaultSearchEngine == .google)
    #expect(result.sourcePresence.contains("browser.default_search_engine"))
    #expect(result.diagnostics.isEmpty)
  }

  @Test(arguments: [
    (#"["node_modules", "vendor"]"#, ["node_modules", "vendor"]),
    ("[]", []),
    ("[\n\n  \"a\", # why ]\n  # \"skipped\"\n  \"b\",\n\n] # after", ["a", "b"]),
    ("[\r\n  \"a\"\r\n]", ["a"]),
    (##"["#", "]", ",", "=", "[", "a\"b"]"##, ["#", "]", ",", "=", "[", "a\"b"]),
    (#"["b", "a", "b", "B", " a ", "*.o"]"#, ["b", "a", "B", " a ", "*.o"]),
  ])
  func readsNoiseNames(value: String, expected: [String]) {
    let result = IbudoConfigLoader().loadConfig(
      source: "[files]\nnoise = \(value)\nshow_noise = true\n",
      sourceURL: URL(fileURLWithPath: "/unused/config.toml"))

    #expect(result.state == .loaded)
    #expect(result.config.files.noise == expected)
    #expect(result.config.files.showNoise)
  }

  @Test(arguments: [
    (#"["a", ""]"#, "files.noise cannot contain an empty name"),
    (#"["a/b"]"#, "files.noise takes names, not paths with /"),
    (#""vendor""#, "Invalid value for files.noise"),
    ("[1]", "Invalid TOML config"),
    (#"[["a"]]"#, "Invalid TOML config"),
    (#"["a" "b"]"#, "Invalid TOML config"),
    ("[,]", "Invalid TOML config"),
    (#"["a"] "b""#, "Invalid TOML config"),
    ("[\n\"a\",", "Invalid TOML config"),
    ("[\"a\n\"]", "Invalid TOML config"),
  ])
  func rejectsBadNoiseValues(value: String, summary: String) {
    let result = IbudoConfigLoader().loadConfig(
      source: "files.noise = \(value)", sourceURL: URL(fileURLWithPath: "/unused/config.toml"))

    #expect(result.config == .defaults)
    #expect(result.diagnostics.map(\.summary) == [summary])
  }

  @Test
  func unknownMultilineArraysAreSkippedWhole() {
    let result = IbudoConfigLoader().loadConfig(
      source: """
        [files]
        unknown = [
          [1, ']'],
          "show_noise = false",
        ]
        show_noise = true
        """,
      sourceURL: URL(fileURLWithPath: "/unused/config.toml"))

    #expect(result.state == .loaded)
    #expect(result.config.files.showNoise)
    #expect(result.unknownKeys == ["files.unknown"])
  }

  @Test
  func downloadsDirectoryIsAbsentByDefault() throws {
    let url = try writeConfig(ConfigurationTemplateWriter.configTemplate)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.downloads.directory == nil)
    #expect(result.config.downloads.resolvedDirectory == nil)
    #expect(!ConfigurationTemplateWriter.configTemplate.contains("downloads"))
  }

  @Test
  func downloadsDirectoryExpandsTilde() {
    let result = IbudoConfigLoader().loadConfig(
      source: """
        [downloads]
        directory = "~/Downloads"
        """,
      sourceURL: URL(fileURLWithPath: "/unused/config.toml"))

    #expect(result.state == .loaded)
    #expect(result.config.downloads.directory == "~/Downloads")
    #expect(
      result.config.downloads.resolvedDirectory
        == NSString(string: "~/Downloads").expandingTildeInPath)
    #expect(IbudoConfig.Downloads(directory: "/tmp/in").resolvedDirectory == "/tmp/in")
  }

  @Test
  func emptyDownloadsDirectoryResetsConfigToDefaults() {
    let result = IbudoConfigLoader().loadConfig(
      source: """
        [downloads]
        directory = ""
        """,
      sourceURL: URL(fileURLWithPath: "/unused/config.toml"))

    #expect(result.state != .loaded)
    #expect(result.config == .defaults)
  }

  @Test(arguments: [false, true])
  func retiredScrollbackSettingDoesNotResetExistingConfig(enabled: Bool) {
    let result = IbudoConfigLoader().loadConfig(
      source: """
        [session]
        restore_on_startup = "empty"
        restore_terminal_scrollback = \(enabled)
        """,
      sourceURL: URL(fileURLWithPath: "/unused/config.toml"))

    #expect(result.state == .loaded)
    #expect(result.config.session.restoreOnStartup == .empty)
    #expect(!result.sourcePresence.contains("session.restore_terminal_scrollback"))
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func missingKeymapConfigUsesDefaults() throws {
    let url = try writeConfig(
      """
      [appearance]
      theme = "gruvbox"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.keymap.leader == Shortcut("ctrl-,"))
    #expect(result.config.keymap.leaderTimeoutMilliseconds == 500)
    #expect(!result.sourcePresence.contains("keymap.leader"))
    #expect(!result.sourcePresence.contains("keymap.leader_timeout_ms"))
    #expect(result.config.keymap.paletteNumberHintDelayMilliseconds == 200)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func loadsExplicitLeaderConfig() throws {
    let url = try writeConfig(
      """
      [keymap]
      leader = "option-space"
      leader_timeout_ms = 1250
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.keymap.leader == Shortcut("option-space"))
    #expect(result.config.keymap.leaderTimeoutMilliseconds == 1250)
    #expect(result.sourcePresence.contains("keymap.leader"))
    #expect(result.sourcePresence.contains("keymap.leader_timeout_ms"))
    #expect(result.diagnostics.isEmpty)
  }

  @Test(arguments: [("git", PanelModeID.git), ("ssh", .ssh), ("none", nil)])
  func loadsFloatingBottomBarAndItsPinnedSidebar(value: String, sidebar: PanelModeID?) throws {
    let url = try writeConfig(
      """
      [appearance]
      bottom_bar = "floating"
      bottom_bar_pinned_sidebar = "\(value)"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.diagnostics.isEmpty)
    #expect(result.config.appearance.bottomBar == .floating)
    #expect(result.config.appearance.bottomBarPinnedSidebar == sidebar)
  }

  @Test
  func loadsBottomBarFadedOpacity() throws {
    let url = try writeConfig(
      """
      [appearance]
      bottom_bar_faded_opacity = 0.35
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.diagnostics.isEmpty)
    #expect(result.config.appearance.bottomBarFadedOpacity == 0.35)
  }

  @Test
  func loadsUnfocusedSplitDimming() throws {
    let url = try writeConfig(
      """
      [appearance]
      unfocused_split_dimming = 0
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.diagnostics.isEmpty)
    #expect(result.config.appearance.unfocusedSplitDimming == 0)
  }

  @Test
  func loadsFloatingPaneBlurAndShadow() throws {
    let url = try writeConfig(
      """
      [appearance]
      floating_pane_blur = 0
      floating_pane_shadow = 0.6
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.diagnostics.isEmpty)
    #expect(result.config.appearance.floatingPaneBlur == 0)
    #expect(result.config.appearance.floatingPaneShadow == 0.6)
  }

  @Test
  func loadsGuiDefaultKeys() throws {
    let url = try writeConfig(
      """
      [appearance]
      sidebar_width = 1200

      [browser]
      terminal_link_destination = "embedded_browser"

      [files]
      preview_wrap_lines = true
      preview_markdown = "rendered"
      show_dotfiles = true
      show_noise = true

      [git]
      show_author_photos = false
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.diagnostics.isEmpty)
    #expect(result.unknownKeys.isEmpty)
    #expect(result.config.appearance.sidebarWidth == 1200)
    #expect(result.config.browser.terminalLinkDestination == .embeddedBrowser)
    #expect(
      result.config.files
        == IbudoConfig.Files(
          previewWrapLines: true, previewMarkdown: .rendered, showDotfiles: true, showNoise: true))
    #expect(result.config.git.showAuthorPhotos == false)
  }

  @Test
  func reportsUnknownKeysInFileOrderButNotLegacyAliases() throws {
    let url = try writeConfig(
      """
      future_flag = true

      [terminal.profile.global]
      font_family = "Maple Mono"
      font_size = 13

      [files]
      future_list = ["target"]
      show_noise = true

      [appearance]
      unknown = 1
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.unknownKeys == ["future_flag", "files.future_list", "appearance.unknown"])
  }

  @Test
  func loadsProgramsSortedByName() throws {
    let url = try writeConfig(
      """
      [terminal]
      nvim_discovery = false

      [terminal.programs.site]
      name = "website"
      command = "pnpm dev --name \\"site # 1\\""
      folder = "~/work/site"
      open_in = "split_down"
      close_on_quit = false
      colour = "red"

      [terminal.programs.lazygit]
      name = "Lazygit"
      command = "lazygit"
      open_in = "floating"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.terminal.nvimDiscovery == false)
    #expect(
      result.config.terminal.programs == [
        TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit", openIn: .floating),
        TerminalProgram(
          id: "site", name: "website", command: #"pnpm dev --name "site # 1""#,
          folder: "~/work/site", openIn: .splitDown, closeOnQuit: false),
      ])
    #expect(result.unknownKeys == ["terminal.programs.site.colour"])
  }

  @Test(arguments: [
    ("[terminal.programs.git]\ncommand = \"git\"", "terminal.programs.git"),
    ("[terminal.programs.git]\nname = \"Git\"", "terminal.programs.git"),
    ("[terminal.programs.Git]\nname = \"Git\"\ncommand = \"git\"", "terminal.programs.Git"),
    ("[terminal.programs.git]\nname = \" \"\ncommand = \"git\"", "terminal.programs.git.name"),
    (
      "[terminal.programs.git]\nname = \"Git\"\ncommand = \"a\\nb\"",
      "terminal.programs.git.command"
    ),
    (
      "[terminal.programs.git]\nname = \"Git\"\ncommand = \"git\"\nfolder = \"work\"",
      "terminal.programs.git.folder"
    ),
    (
      "[terminal.programs.git]\nname = \"Git\"\ncommand = \"git\"\nopen_in = \"popup\"",
      "terminal.programs.git.open_in"
    ),
  ])
  func rejectsAnInvalidProgram(source: String, location: String) throws {
    let result = IbudoConfigLoader().loadConfig(from: try writeConfig(source))

    #expect(result.state == .defaulted)
    #expect(result.diagnostics.map(\.location) == [location])
  }

  @Test
  func loadsPaletteNumberHintDelay() throws {
    let url = try writeConfig(
      """
      [keymap]
      palette_number_hint_delay_ms = 0
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.keymap.paletteNumberHintDelayMilliseconds == 0)
    #expect(result.sourcePresence.contains("keymap.palette_number_hint_delay_ms"))
    #expect(result.diagnostics.isEmpty)
  }

  @Test(arguments: [
    """
    [appearance]
    theme_source = "ghostty"
    theme = "gruvbox"
    background_opacity = 0.5
    background_glass = "regular"
    unknown = "ignored"

    [future]
    enabled = true
    """,
    """
    [appearance]
    theme = "gruvbox"

    [future]
    items = ["a"]
    """,
    """
    future_flag = true

    [appearance]
    theme = "gruvbox"
    """,
  ])
  func ignoresUnknownConfigSectionsAndKeys(source: String) throws {
    let url = try writeConfig(source)
    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.theme == "gruvbox")
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func missingThemeMeansNothingIsPicked() throws {
    let result = IbudoConfigLoader().loadConfig(from: try writeConfig("[appearance]\n"))

    #expect(result.config.appearance.themeSource == .default)
    #expect(result.config.appearance.theme == nil)
    #expect(result.config.appearance.pickedThemeID == nil)
  }

  @Test(
    arguments: [
      ("ghostty", "gruvbox", "ghostty:gruvbox"),
      ("vscode", "gruvbox-dark-hard", "bundled:gruvbox-dark-hard"),
      ("vscode", "installed:mine", "installed:mine"),
      ("default", "gruvbox", nil),
    ] as [(String, String, String?)])
  func pickedThemeIDQualifiesTheName(source: String, theme: String, expected: String?) throws {
    let url = try writeConfig(
      "[appearance]\ntheme_source = \"\(source)\"\ntheme = \"\(theme)\"\n")
    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.pickedThemeID == expected)
  }

  @Test
  func escapedStringsRoundTripFromRenderedConfigTemplate() throws {
    var config = IbudoConfig.defaults
    config.ghostty.configPath = #"C:\Users\example\ghostty\config"#
    let url = try writeConfig(ConfigurationTemplateWriter.configTemplate(for: config))

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.ghostty.configPath == #"C:\Users\example\ghostty\config"#)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func escapedTerminalProfileStringsLoadFromExplicitConfig() throws {
    let url = try writeConfig(
      """
      [terminal.profile.global]
      font_family = "Maple \\"Mono\\""
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.monoFont == "Maple \"Mono\"")
    #expect(result.sourcePresence.contains("terminal.profile.global.font_family"))
    #expect(result.diagnostics.isEmpty)
  }

  @Test(arguments: invalidConfigCases)
  func invalidConfigIsRejected(testCase: InvalidConfigCase) throws {
    let url = try writeConfig(testCase.source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    if let expectedDomain = testCase.expectedDomain {
      #expect(result.diagnostics.first?.domain == expectedDomain)
    }
    if let expectedLocation = testCase.expectedLocation {
      #expect(result.diagnostics.first?.location == expectedLocation)
    }
    if let expectedSeverity = testCase.expectedSeverity {
      #expect(result.diagnostics.first?.severity == expectedSeverity)
    }
    if testCase.preservesSource {
      #expect(try String(contentsOf: url, encoding: .utf8) == testCase.source)
    }
  }

  private func writeConfig(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-config-loader-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try source.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}

struct InvalidConfigCase: Sendable, CustomStringConvertible {
  let name: String
  let source: String
  let expectedDomain: DiagnosticDomain?
  let expectedLocation: String?
  let expectedSeverity: DiagnosticSeverity?
  let preservesSource: Bool

  var description: String { name }
}

private let invalidConfigCases = [
  InvalidConfigCase(
    name: "malformed quoted string",
    source: """
      [appearance]
      theme = "gru"vbox"
      """,
    expectedDomain: .config,
    expectedLocation: nil,
    expectedSeverity: nil,
    preservesSource: false
  ),
  InvalidConfigCase(
    name: "out-of-range background opacity",
    source: """
      [appearance]
      background_opacity = 2.0
      """,
    expectedDomain: .config,
    expectedLocation: "appearance.background_opacity",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "bottom bar faded opacity above its range",
    source: """
      [appearance]
      bottom_bar_faded_opacity = 0.5
      """,
    expectedDomain: .config,
    expectedLocation: "appearance.bottom_bar_faded_opacity",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "unfocused split dimming above its range",
    source: """
      [appearance]
      unfocused_split_dimming = 0.9
      """,
    expectedDomain: .config,
    expectedLocation: "appearance.unfocused_split_dimming",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "sidebar width below its range",
    source: """
      [appearance]
      sidebar_width = 319
      """,
    expectedDomain: .config,
    expectedLocation: "appearance.sidebar_width",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "non-boolean files toggle",
    source: """
      [files]
      show_dotfiles = "yes"
      """,
    expectedDomain: .config,
    expectedLocation: "files.show_dotfiles",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "unknown Markdown preview mode",
    source: """
      [files]
      preview_markdown = "html"
      """,
    expectedDomain: .config,
    expectedLocation: "files.preview_markdown",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "invalid leader shortcut",
    source: """
      [keymap]
      leader = "cmd-cmd-p"
      """,
    expectedDomain: .config,
    expectedLocation: "keymap.leader",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "out-of-range leader timeout",
    source: """
      [keymap]
      leader_timeout_ms = 5001
      """,
    expectedDomain: .config,
    expectedLocation: "keymap.leader_timeout_ms",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "negative palette number hint delay",
    source: """
      [keymap]
      palette_number_hint_delay_ms = -1
      """,
    expectedDomain: .config,
    expectedLocation: "keymap.palette_number_hint_delay_ms",
    expectedSeverity: nil,
    preservesSource: true
  ),
  InvalidConfigCase(
    name: "unknown pinned sidebar",
    source: """
      [appearance]
      bottom_bar_pinned_sidebar = "terminal"
      """,
    expectedDomain: .config,
    expectedLocation: "appearance.bottom_bar_pinned_sidebar",
    expectedSeverity: nil,
    preservesSource: false
  ),
  InvalidConfigCase(
    name: "unsupported background glass",
    source: """
      [appearance]
      background_glass = "frosted"
      """,
    expectedDomain: .config,
    expectedLocation: "appearance.background_glass",
    expectedSeverity: nil,
    preservesSource: false
  ),
  InvalidConfigCase(
    name: "unsupported browser search engine",
    source: """
      [browser]
      default_search_engine = "bing"
      """,
    expectedDomain: .config,
    expectedLocation: "browser.default_search_engine",
    expectedSeverity: nil,
    preservesSource: false
  ),
  InvalidConfigCase(
    name: "malformed TOML",
    source: "[appearance",
    expectedDomain: nil,
    expectedLocation: nil,
    expectedSeverity: .error,
    preservesSource: true
  ),
]
