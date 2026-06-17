import IbudoCore
import XCTest

@testable import IbudoStorage

final class ConfigurationTemplateWriterTests: XCTestCase {
  func testCreatesMissingConfigAndKeymapTemplates() throws {
    let root = temporaryDirectory()
    let resolver = ConfigurationPathResolver.testing(configRootURL: root)
    let paths = try resolver.paths()

    let result = try ConfigurationTemplateWriter().writeMissingTemplates(paths: paths)

    XCTAssertEqual(result.createdFiles, [.config, .keymap])
    XCTAssertTrue(FileManager.default.fileExists(atPath: paths.configURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: paths.keymapURL.path))
    XCTAssertTrue(
      try String(contentsOf: paths.configURL, encoding: .utf8).contains("background_opacity = 0.5"))
    XCTAssertFalse(
      try String(contentsOf: paths.configURL, encoding: .utf8).contains("[terminal.profile.global]")
    )
    XCTAssertTrue(
      try String(contentsOf: paths.keymapURL, encoding: .utf8).contains(
        "\"cmd-p\": \"command_palette.open\""))
  }

  func testConfigTemplateLoadsAsRuntimeDefaults() throws {
    let url = temporaryDirectory().appendingPathComponent("config.toml")
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ConfigurationTemplateWriter.configTemplate.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config, .defaults)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testKeymapTemplateLoadsAsRuntimeDefaults() throws {
    let url = temporaryDirectory().appendingPathComponent("keymap.jsonc")
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ConfigurationTemplateWriter.keymapTemplate.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testConfigTemplateRendersFromSuppliedDefaults() {
    var config = IbudoConfig.defaults
    config.appearance.theme = "solarized-dark"
    config.appearance.backgroundOpacity = 0.42
    config.appearance.backgroundGlass = .clear
    config.notifications.keepRecent = 321

    let template = ConfigurationTemplateWriter.configTemplate(for: config)

    XCTAssertTrue(template.contains("theme = \"solarized-dark\""))
    XCTAssertTrue(template.contains("background_opacity = 0.42"))
    XCTAssertTrue(template.contains("background_glass = \"clear\""))
    XCTAssertFalse(template.contains("background_blur"))
    XCTAssertFalse(template.contains("[terminal.profile.global]"))
    XCTAssertTrue(template.contains("keep_recent = 321"))
  }

  func testKeymapTemplateRendersFromSuppliedDefaults() {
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

    XCTAssertTrue(template.contains("\"cmd-y\": \"workspace.custom\""))
    XCTAssertTrue(
      template.contains("\"backspace\": [\"git.discard_custom\", { \"target\": \"selection\" }]"))
    XCTAssertFalse(template.contains("command_palette.open"))
  }

  func testDoesNotOverwriteExistingFiles() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let resolver = ConfigurationPathResolver.testing(configRootURL: root)
    let paths = try resolver.paths()
    try "broken but user-authored".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "[]".write(to: paths.keymapURL, atomically: true, encoding: .utf8)

    let result = try ConfigurationTemplateWriter().writeMissingTemplates(paths: paths)

    XCTAssertTrue(result.createdFiles.isEmpty)
    XCTAssertEqual(
      try String(contentsOf: paths.configURL, encoding: .utf8), "broken but user-authored")
    XCTAssertEqual(try String(contentsOf: paths.keymapURL, encoding: .utf8), "[]")
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ibudo-configuration-template-tests-\(UUID().uuidString)", isDirectory: true)
  }
}
