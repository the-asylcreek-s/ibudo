import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("ConfigurationBootstrapper")
struct ConfigurationBootstrapperSwiftPMTests {
  @Test
  func bootstrapCreatesMissingFilesAndLoadsDefaults() throws {
    let root = temporaryDirectory()
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))

    let result = try bootstrapper.bootstrap()

    #expect(result.config == .defaults)
    #expect(result.keymap == .defaults)
    #expect(result.createdFiles == [.config, .keymap])
    #expect(!result.configSourcePresence.contains("terminal.profile.global.font_family"))
    #expect(!result.configSourcePresence.contains("appearance.mono_font"))
    #expect(result.diagnostics.isEmpty)
    #expect(FileManager.default.fileExists(atPath: result.paths.configURL.path))
    #expect(FileManager.default.fileExists(atPath: result.paths.keymapURL.path))
  }

  @Test
  func bootstrapFallsBackForInvalidFiles() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try "background_opacity =".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "{".write(to: paths.keymapURL, atomically: true, encoding: .utf8)

    let result = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()

    #expect(result.config == .defaults)
    #expect(result.keymap == .defaults)
    #expect(result.diagnostics.map(\.domain) == [.config, .keymap])
  }

  @Test
  func bootstrapReturnsDefaultsAndDiagnosticsWhenTemplateWriteFails() throws {
    let rootFile = temporaryDirectory()
    try "not a directory".write(to: rootFile, atomically: true, encoding: .utf8)

    let result = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: rootFile))
      .bootstrap()

    #expect(result.config == .defaults)
    #expect(result.keymap == .defaults)
    #expect(result.configState == .defaulted)
    #expect(result.keymapState == .defaulted)
    #expect(result.createdFiles.isEmpty)
    #expect(result.diagnostics.map(\.domain) == [.config, .keymap])
    #expect(result.diagnostics.map(\.recovery) == [.needsUserAction, .needsUserAction])
  }

  @Test
  func bootstrapReportsPartialTemplateWriteFailure() throws {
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

    #expect(result.createdFiles == [.config])
    #expect(result.configState == .loaded)
    #expect(result.keymapState == .defaulted)
    #expect(result.diagnostics.map(\.domain) == [.keymap])
    #expect(FileManager.default.fileExists(atPath: result.paths.configURL.path))
    #expect(!FileManager.default.fileExists(atPath: result.paths.keymapURL.path))
  }

  @Test
  func reloadKeepsPreviousValidStateWhenReloadIsInvalid() throws {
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

    #expect(reloaded.config == first.config)
    #expect(reloaded.configSourcePresence == first.configSourcePresence)
    #expect(reloaded.keymap == first.keymap)
    #expect(reloaded.diagnostics.count == 2)
  }

  @Test
  func reloadKeepsPreviousValidStateWhenLeaderReloadIsInvalid() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [keymap]
    leader = "option-space"
    leader_timeout_ms = 1250
    palette_number_hint_delay_ms = 450
    future_key = 1
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    try """
    [
      { "context": "Workspace", "bindings": { "<leader> w": "workspace_tab.next" } }
    ]
    """.write(to: paths.keymapURL, atomically: true, encoding: .utf8)
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()
    #expect(first.config.keymap.leader == Shortcut("option-space"))
    #expect(first.config.keymap.leader != IbudoConfig.defaults.keymap.leader)
    #expect(first.config.keymap.leaderTimeoutMilliseconds == 1250)
    #expect(first.config.keymap.leaderTimeoutMilliseconds != IbudoConfig.defaults.keymap.leaderTimeoutMilliseconds)
    #expect(first.configSourcePresence.contains("keymap.leader"))
    #expect(first.configSourcePresence.contains("keymap.leader_timeout_ms"))
    #expect(first.config.keymap.paletteNumberHintDelayMilliseconds == 450)
    #expect(first.keymap.leaderBindings.suffix(1) == [
      LeaderKeymapBinding(
        context: .workspace,
        sequence: LeaderSequence(keys: ["w"]),
        value: .action("workspace_tab.next", payload: [:])
      )
    ])
    #expect(first.keymap != IbudoKeymap.defaults)
    #expect(first.diagnostics.isEmpty)
    #expect(first.unknownKeys == ["keymap.future_key"])

    try """
    [keymap]
    leader = "cmd-cmd-p"
    leader_timeout_ms = 1250
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    try """
    [
      { "context": "Workspace", "bindings": { "<leader> cmd-p": "workspace_tab.next" } }
    ]
    """.write(to: paths.keymapURL, atomically: true, encoding: .utf8)
    let reloaded = try bootstrapper.reload(previousValid: first)

    #expect(reloaded.config == first.config)
    #expect(reloaded.configSourcePresence == first.configSourcePresence)
    #expect(reloaded.unknownKeys == first.unknownKeys)
    #expect(reloaded.keymap == first.keymap)
    #expect(reloaded.diagnostics.map(\.domain) == [.config, .keymap])
    #expect(reloaded.diagnostics.map(\.location) == ["keymap.leader", "<leader> cmd-p"])
  }

  @Test
  func reloadUsesDefaultsWhenFilesAreDeleted() throws {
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

    #expect(reloaded.config == .defaults)
    #expect(reloaded.configSourcePresence.allKeys.isEmpty)
    #expect(reloaded.keymap == .defaults)
    #expect(reloaded.diagnostics.isEmpty)
  }

  @Test
  func laterValidReloadApplies() throws {
    let root = temporaryDirectory()
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()

    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [appearance]
    background_opacity = 0.5
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let reloaded = try bootstrapper.reload(previousValid: first)

    #expect(reloaded.config.appearance.backgroundOpacity == 0.5)
    #expect(reloaded.configSourcePresence.contains("appearance.background_opacity"))
    #expect(reloaded.diagnostics.isEmpty)
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ibudo-configuration-bootstrapper-tests-\(UUID().uuidString)", isDirectory: true)
  }
}
