import Foundation
import IbudoCore
@testable import IbudoStorage
import Testing

@Suite("ConfigurationTemplateWriter")
struct ConfigurationTemplateWriterSwiftPMTests {
  @Test
  func keymapWrapperUsesSuppliedSchemaURLAndRoundTripsDefaults() throws {
    let schemaURL = URL(
      fileURLWithPath: "/Applications/Ibudo Debug.app/Contents/Resources/schemas/keymap.schema.json"
    )
    let template = ConfigurationTemplateWriter.keymapTemplate(for: .defaults, schemaURL: schemaURL)
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(template.utf8)) as? [String: Any])
    #expect(document["$schema"] as? String == schemaURL.absoluteString)
    #expect(document["keymap"] is [[String: Any]])
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let url = root.appendingPathComponent("keymap.jsonc")
    try template.write(to: url, atomically: true, encoding: .utf8)
    let loaded = IbudoKeymapLoader().loadKeymap(from: url)
    #expect(loaded.state == .loaded)
    #expect(loaded.keymap == .defaults)
    #expect(loaded.diagnostics.isEmpty)
  }

  @Test
  func configTemplateLoadsAsRuntimeDefaults() throws {
    let url = temporaryDirectory().appendingPathComponent("config.toml")
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ConfigurationTemplateWriter.configTemplate.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config == .defaults)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func keymapTemplateLoadsAsRuntimeDefaults() throws {
    let url = temporaryDirectory().appendingPathComponent("keymap.jsonc")
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ConfigurationTemplateWriter.keymapTemplate.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap == .defaults)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func defaultTemplatePicksNoTheme() {
    let template = ConfigurationTemplateWriter.configTemplate(for: .defaults)

    #expect(template.contains("theme_source = \"default\""))
    #expect(!template.contains("\ntheme = "))
  }

  @Test
  func configTemplateRendersFromSuppliedDefaults() {
    var config = IbudoConfig.defaults
    config.appearance.themeSource = .ghostty
    config.appearance.theme = "solarized-dark"
    config.appearance.backgroundOpacity = 0.42
    config.appearance.backgroundGlass = .clear
    config.appearance.bottomBarFadedOpacity = 0.1
    config.appearance.unfocusedSplitDimming = 0.3
    config.appearance.floatingPaneBlur = 0.25
    config.appearance.floatingPaneShadow = 0.75
    config.keymap.leader = Shortcut("ctrl-space")
    config.keymap.leaderTimeoutMilliseconds = 750
    config.keymap.paletteNumberHintDelayMilliseconds = 120
    config.browser.defaultSearchEngine = .google
    config.browser.pullRequestOpenDestination = .embeddedBrowser
    config.terminal.newPanePosition = .afterCurrent
    config.terminal.paneResizeStep = 50
    config.appearance.sidebarWidth = 480
    config.browser.terminalLinkDestination = .embeddedBrowser
    config.files = IbudoConfig.Files(
      previewWrapLines: true, previewMarkdown: .rendered, showDotfiles: true, showNoise: true)
    config.git.showAuthorPhotos = false

    let template = ConfigurationTemplateWriter.configTemplate(for: config)

    #expect(template.contains("theme_source = \"ghostty\""))
    #expect(template.contains("theme = \"solarized-dark\""))
    #expect(template.contains("background_opacity = 0.42"))
    #expect(template.contains("background_glass = \"clear\""))
    #expect(template.contains("bottom_bar_faded_opacity = 0.1"))
    #expect(template.contains("unfocused_split_dimming = 0.3"))
    #expect(template.contains("floating_pane_blur = 0.25"))
    #expect(template.contains("floating_pane_shadow = 0.75"))
    #expect(template.contains("leader = \"ctrl-space\""))
    #expect(template.contains("leader_timeout_ms = 750"))
    #expect(template.contains("palette_number_hint_delay_ms = 120"))
    #expect(template.contains("default_search_engine = \"google\""))
    #expect(template.contains("pull_request_open_destination = \"embedded_browser\""))
    #expect(!template.contains("background_blur"))
    #expect(!template.contains("restore_terminal_scrollback"))
    #expect(!template.contains("[terminal.profile.global]"))
    for removed in [
      "per_pane", "restore_composer_draft", "composer_sent_limit", "recent_locations_limit",
      "keep_recent",
    ] {
      #expect(!template.contains(removed))
    }
    #expect(template.contains("new_pane_position = \"after_current\""))
    #expect(template.contains("new_tab_position = \"end\""))
    #expect(template.contains("pane_resize_step = 50"))
    #expect(template.contains("nvim_discovery = true"))
    #expect(template.contains("tmux_discovery = true"))
    #expect(template.contains("sidebar_width = 480"))
    #expect(template.contains("terminal_link_destination = \"embedded_browser\""))
    #expect(
      template.contains(
        """
        [files]
        preview_wrap_lines = true
        preview_markdown = "rendered"
        show_dotfiles = true
        show_noise = true

        [git]
        show_author_photos = false
        """))
  }

  @Test
  func keymapTemplateRendersFromSuppliedDefaults() {
    let keymap = IbudoKeymap(bindings: [
      KeymapBinding(
        context: .workspace,
        shortcut: Shortcut("cmd-y"),
        value: .action("workspace.custom", payload: [:])
      ),
      KeymapBinding(
        context: .gitPanel,
        shortcut: Shortcut("backspace"),
        value: .action("git.discard_custom", payload: ["target": .string("selection")])
      ),
    ])

    let template = ConfigurationTemplateWriter.keymapTemplate(for: keymap)

    #expect(template.contains("\"cmd-y\": \"workspace.custom\""))
    #expect(
      template.contains("\"backspace\": [\"git.discard_custom\", { \"target\": \"selection\" }]"))
    #expect(!template.contains("command_palette.open"))
  }

  @Test
  func doesNotOverwriteExistingFiles() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let resolver = ConfigurationPathResolver.testing(configRootURL: root)
    let paths = try resolver.paths()
    try "broken but user-authored".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "[]".write(to: paths.keymapURL, atomically: true, encoding: .utf8)

    let result = try ConfigurationTemplateWriter().writeMissingTemplates(paths: paths)

    #expect(result.createdFiles.isEmpty)
    #expect(try String(contentsOf: paths.configURL, encoding: .utf8) == "broken but user-authored")
    #expect(try String(contentsOf: paths.keymapURL, encoding: .utf8) == "[]")
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ibudo-configuration-template-tests-\(UUID().uuidString)", isDirectory: true)
  }
}
