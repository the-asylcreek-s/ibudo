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
  func loadsValidConfigWithDocumentedDefaults() throws {
    let url = try writeConfig(ConfigurationTemplateWriter.configTemplate)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.backgroundOpacity == 0.5)
    #expect(result.config.appearance.backgroundGlass == .regular)
    #expect(result.config.keymap.leader == Shortcut("ctrl-,"))
    #expect(result.config.keymap.leaderTimeoutMilliseconds == 500)
    #expect(result.config.session.restoreOnStartup == .lastSession)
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

  @Test
  func ignoresUnknownSectionsAndKeys() throws {
    let url = try writeConfig(
      """
      [appearance]
      theme_source = "ghostty"
      theme = "gruvbox"
      background_opacity = 0.5
      background_glass = "regular"
      unknown = "ignored"

      [future]
      enabled = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.theme == "gruvbox")
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func ignoresUnsupportedValuesOnUnknownKeys() throws {
    let url = try writeConfig(
      """
      [appearance]
      theme = "gruvbox"

      [future]
      items = ["a"]
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.theme == "gruvbox")
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func ignoresUnknownTopLevelKeys() throws {
    let url = try writeConfig(
      """
      future_flag = true

      [appearance]
      theme = "gruvbox"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.theme == "gruvbox")
    #expect(result.diagnostics.isEmpty)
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
    #expect(result.config.terminal.global.fontFamily == "Maple \"Mono\"")
    #expect(result.sourcePresence.contains("terminal.profile.global.font_family"))
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func malformedQuotedStringRejectsConfig() throws {
    let url = try writeConfig(
      """
      [appearance]
      theme = "gru"vbox"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .defaulted)
    #expect(result.config == .defaults)
    #expect(result.diagnostics.first?.domain == .config)
  }

  @Test
  func invalidKnownValueRejectsConfigAndKeepsFileUntouched() throws {
    let source = """
      [appearance]
      background_opacity = 2.0
      """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.domain == .config)
    #expect(result.diagnostics.first?.location == "appearance.background_opacity")
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
  }

  @Test
  func invalidLeaderShortcutRejectsConfigAndKeepsFileUntouched() throws {
    let source = """
      [keymap]
      leader = "cmd-cmd-p"
      """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.domain == .config)
    #expect(result.diagnostics.first?.location == "keymap.leader")
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
  }

  @Test
  func invalidLeaderTimeoutRejectsConfigAndKeepsFileUntouched() throws {
    let source = """
      [keymap]
      leader_timeout_ms = 5001
      """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.domain == .config)
    #expect(result.diagnostics.first?.location == "keymap.leader_timeout_ms")
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
  }

  @Test
  func invalidBackgroundGlassRejectsConfig() throws {
    let source = """
      [appearance]
      background_glass = "frosted"
      """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.domain == .config)
    #expect(result.diagnostics.first?.location == "appearance.background_glass")
  }

  @Test
  func invalidTomlRejectsConfigAndKeepsFileUntouched() throws {
    let source = "[appearance"
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.config == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.severity == .error)
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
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
