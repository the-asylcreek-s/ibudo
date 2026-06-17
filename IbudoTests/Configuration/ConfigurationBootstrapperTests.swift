import XCTest

@testable import IbudoStorage

final class ConfigurationBootstrapperTests: XCTestCase {
  func testBootstrapCreatesMissingFilesAndLoadsDefaults() throws {
    let root = temporaryDirectory()
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))

    let result = try bootstrapper.bootstrap()

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(result.createdFiles, [.config, .keymap])
    XCTAssertFalse(result.configSourcePresence.contains("terminal.profile.global.font_family"))
    XCTAssertTrue(result.diagnostics.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: result.paths.configURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: result.paths.keymapURL.path))
  }

  func testBootstrapFallsBackForInvalidFiles() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try "background_opacity =".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "{".write(to: paths.keymapURL, atomically: true, encoding: .utf8)

    let result = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(result.diagnostics.map(\.domain), [.config, .keymap])
  }

  func testBootstrapReturnsDefaultsAndDiagnosticsWhenTemplateWriteFails() throws {
    let rootFile = temporaryDirectory()
    try "not a directory".write(to: rootFile, atomically: true, encoding: .utf8)

    let result = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: rootFile))
      .bootstrap()

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(result.configState, .defaulted)
    XCTAssertEqual(result.keymapState, .defaulted)
    XCTAssertTrue(result.createdFiles.isEmpty)
    XCTAssertEqual(result.diagnostics.map(\.domain), [.config, .keymap])
    XCTAssertEqual(result.diagnostics.map(\.recovery), [.needsUserAction, .needsUserAction])
  }

  func testBootstrapReportsPartialTemplateWriteFailure() throws {
    let root = temporaryDirectory()
    let writer = ConfigurationTemplateWriter(writeText: { source, url in
      if url.lastPathComponent == "keymap.jsonc" {
        throw CocoaError(.fileWriteNoPermission)
      }
      try source.write(to: url, atomically: true, encoding: .utf8)
    })

    let result = try ConfigurationBootstrapper(
      pathResolver: .testing(configRootURL: root),
      templateWriter: writer
    ).bootstrap()

    XCTAssertEqual(result.createdFiles, [.config])
    XCTAssertEqual(result.configState, .loaded)
    XCTAssertEqual(result.keymapState, .defaulted)
    XCTAssertEqual(result.diagnostics.map(\.domain), [.keymap])
    XCTAssertTrue(FileManager.default.fileExists(atPath: result.paths.configURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: result.paths.keymapURL.path))
  }

  func testReloadKeepsPreviousValidStateWhenReloadIsInvalid() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try ConfigurationTemplateWriter.configTemplate.write(
      to: paths.configURL, atomically: true, encoding: .utf8)
    try ConfigurationTemplateWriter.keymapTemplate.write(
      to: paths.keymapURL, atomically: true, encoding: .utf8)
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()

    try """
    [appearance]
    background_opacity = 9
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "{".write(to: paths.keymapURL, atomically: true, encoding: .utf8)
    let reloaded = try bootstrapper.reload(previousValid: first)

    XCTAssertEqual(reloaded.config, first.config)
    XCTAssertEqual(reloaded.configSourcePresence, first.configSourcePresence)
    XCTAssertEqual(reloaded.keymap, first.keymap)
    XCTAssertEqual(reloaded.diagnostics.count, 2)
  }

  func testReloadUsesDefaultsWhenFilesAreDeleted() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [appearance]
    background_opacity = 0.5
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    try """
    [
      { "context": "Workspace", "bindings": { "cmd-p": "settings.open" } }
    ]
    """.write(to: paths.keymapURL, atomically: true, encoding: .utf8)
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()

    try FileManager.default.removeItem(at: paths.configURL)
    try FileManager.default.removeItem(at: paths.keymapURL)
    let reloaded = try bootstrapper.reload(previousValid: first)

    XCTAssertEqual(reloaded.config, .defaults)
    XCTAssertTrue(reloaded.configSourcePresence.allKeys.isEmpty)
    XCTAssertEqual(reloaded.keymap, .defaults)
    XCTAssertTrue(reloaded.diagnostics.isEmpty)
  }

  func testLaterValidReloadApplies() throws {
    let root = temporaryDirectory()
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()

    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [appearance]
    background_opacity = 0.5
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let reloaded = try bootstrapper.reload(previousValid: first)

    XCTAssertEqual(reloaded.config.appearance.backgroundOpacity, 0.5)
    XCTAssertTrue(reloaded.configSourcePresence.contains("appearance.background_opacity"))
    XCTAssertTrue(reloaded.diagnostics.isEmpty)
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ibudo-configuration-bootstrapper-tests-\(UUID().uuidString)", isDirectory: true)
  }
}
