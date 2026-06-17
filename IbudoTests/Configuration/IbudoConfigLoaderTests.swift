import XCTest

@testable import IbudoStorage

final class IbudoConfigLoaderTests: XCTestCase {
  func testLoadsDefaultConfigWhenFileIsMissing() {
    let result = IbudoConfigLoader().loadConfig(
      from: URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).toml"))

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testLoadsValidConfigWithDocumentedDefaults() throws {
    let url = try writeConfig(ConfigurationTemplateWriter.configTemplate)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.appearance.backgroundOpacity, 0.5)
    XCTAssertEqual(result.config.appearance.backgroundGlass, .regular)
    XCTAssertEqual(result.config.session.restoreOnStartup, .lastSession)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testIgnoresUnknownSectionsAndKeys() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.appearance.theme, "gruvbox")
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testIgnoresUnsupportedValuesOnUnknownKeys() throws {
    let url = try writeConfig(
      """
      [appearance]
      theme = "gruvbox"

      [future]
      items = ["a"]
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.appearance.theme, "gruvbox")
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testIgnoresUnknownTopLevelKeys() throws {
    let url = try writeConfig(
      """
      future_flag = true

      [appearance]
      theme = "gruvbox"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.appearance.theme, "gruvbox")
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testEscapedStringsRoundTripFromRenderedConfigTemplate() throws {
    var config = IbudoConfig.defaults
    config.ghostty.configPath = #"C:\Users\example\ghostty\config"#
    let url = try writeConfig(ConfigurationTemplateWriter.configTemplate(for: config))

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.ghostty.configPath, #"C:\Users\example\ghostty\config"#)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testEscapedTerminalProfileStringsLoadFromExplicitConfig() throws {
    let url = try writeConfig(
      """
      [terminal.profile.global]
      font_family = "Maple \\"Mono\\""
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.terminal.global.fontFamily, "Maple \"Mono\"")
    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.font_family"))
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testMalformedQuotedStringRejectsConfig() throws {
    let url = try writeConfig(
      """
      [appearance]
      theme = "gru"vbox"
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.diagnostics.first?.domain, .config)
  }

  func testInvalidKnownValueRejectsConfigAndKeepsFileUntouched() throws {
    let source = """
      [appearance]
      background_opacity = 2.0
      """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.domain, .config)
    XCTAssertEqual(result.diagnostics.first?.location, "appearance.background_opacity")
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
  }

  func testInvalidBackgroundGlassRejectsConfig() throws {
    let source = """
      [appearance]
      background_glass = "frosted"
      """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.domain, .config)
    XCTAssertEqual(result.diagnostics.first?.location, "appearance.background_glass")
  }

  func testInvalidTomlRejectsConfigAndKeepsFileUntouched() throws {
    let source = "[appearance"
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.severity, .error)
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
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
