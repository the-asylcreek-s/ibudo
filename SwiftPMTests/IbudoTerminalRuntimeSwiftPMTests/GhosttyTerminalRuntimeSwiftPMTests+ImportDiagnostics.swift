import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

private let importWarningBadLines = [
  "cursor-style = blok",
  "some-future-key = true",
  "theme = NoSuchTheme-\(UUID().uuidString)",
]

// Run with XDG_CONFIG_HOME pointing at an empty directory so a machine's own
// ~/.config/ghostty does not change what the imported file resolves.
@MainActor
extension GhosttyTerminalRuntimeSPMTests {
  @Test(arguments: importWarningBadLines)
  func testImportWithBadLineLaunchesWithWarning(badLine: String) throws {
    let imported = try makeImportedConfig("\(badLine)\nfont-size = 19\n")
    defer { try? FileManager.default.removeItem(at: imported) }
    let configuration = importedConfiguration(path: imported.path)
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-import-warning")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: configuration
      )
    )

    let snapshot = try #require(adapter.debugSnapshot(for: paneID))
    #expect(snapshot.configFingerprint == configuration.fingerprint)
    #expect(snapshot.configLayerNames.contains("imported_ghostty"))
    #expect(snapshot.configLayerNames.contains("runtime_overrides"))
    #expect(!snapshot.configDiagnostics.isEmpty)
    #expect(snapshot.configDiagnostics.allSatisfy { $0.diagnosticCode == "terminal_config_import_warning" })
    #expect(adapter.debugRenderedConfiguration(for: paneID)?.contains("background-opacity = 0") == true)
  }

  @Test(arguments: importWarningBadLines)
  func testReloadWithBadImportLineAppliesAndCarriesWarning(badLine: String) throws {
    let imported = try makeImportedConfig("font-size = 19\n")
    defer { try? FileManager.default.removeItem(at: imported) }
    let configuration = importedConfiguration(path: imported.path)
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-import-warning-reload")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: configuration
      )
    )
    #expect(try #require(adapter.debugSnapshot(for: paneID)).configDiagnostics.isEmpty)

    try "\(badLine)\nfont-size = 21\n".write(to: imported, atomically: true, encoding: .utf8)
    let result = adapter.reloadConfiguration(configuration, for: paneID, source: .explicitAction)

    #expect(result == .applied(paneID, fingerprint: configuration.fingerprint))
    let diagnostics = try #require(adapter.debugSnapshot(for: paneID)).configDiagnostics
    #expect(!diagnostics.isEmpty)
    #expect(diagnostics.allSatisfy { $0.diagnosticCode == "terminal_config_import_warning" })

    try "font-size = 22\n".write(to: imported, atomically: true, encoding: .utf8)
    #expect(
      adapter.reloadConfiguration(configuration, for: paneID, source: .explicitAction)
        == .applied(paneID, fingerprint: configuration.fingerprint))
    #expect(try #require(adapter.debugSnapshot(for: paneID)).configDiagnostics.isEmpty)
  }

  @Test(arguments: importWarningBadLines)
  func testImportWarningsReportOnlyTheImport(badLine: String) throws {
    let imported = try makeImportedConfig("\(badLine)\n")
    defer { try? FileManager.default.removeItem(at: imported) }

    let warnings = GhosttyTerminalRuntimeAdapter.importWarnings(
      for: importedConfiguration(path: imported.path))
    #expect(!warnings.isEmpty)
    #expect(warnings.allSatisfy { $0.diagnosticCode == "terminal_config_import_warning" })

    try "font-size = 19\n".write(to: imported, atomically: true, encoding: .utf8)
    #expect(GhosttyTerminalRuntimeAdapter.importWarnings(for: importedConfiguration(path: imported.path)).isEmpty)
  }

  @Test func testGeneratedLayerErrorRejectsReloadAndKeepsPreviousConfiguration() throws {
    let imported = try makeImportedConfig("some-future-key = true\n")
    defer { try? FileManager.default.removeItem(at: imported) }
    let configuration = importedConfiguration(path: imported.path)
    let adapter = GhosttyTerminalRuntimeAdapter(localServerSocketPath: unreachableLocalServerSocketPath)
    let paneID = PaneContentID("pane-generated-layer-reload")
    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp",
        effectiveConfiguration: configuration
      )
    )

    let rejected = importedConfiguration(
      path: imported.path, overrides: [.custom("not-a-real-ghostty-option", "true")])
    let result = adapter.reloadConfiguration(rejected, for: paneID, source: .explicitAction)

    #expect(
      result
        == .failed(
          TerminalConfigReloadFailure(
            paneContentID: paneID,
            diagnosticCode: "terminal_config_runtime_rejected",
            message: "Terminal runtime rejected generated configuration.")))
    #expect(adapter.debugSnapshot(for: paneID)?.configFingerprint == configuration.fingerprint)
  }

  private func makeImportedConfig(_ contents: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-import-warning-\(UUID().uuidString).conf")
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  private func importedConfiguration(
    path: String, overrides: [TerminalConfigOverride] = []
  ) -> EffectiveTerminalConfiguration {
    TerminalConfigSandwichRenderer().render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: path,
        shouldReadImportedGhosttyConfig: true,
        explicitIbudoOverrides: overrides
      ))
  }
}
