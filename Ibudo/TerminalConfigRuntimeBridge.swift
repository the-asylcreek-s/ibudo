import Foundation
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

typealias TerminalRuntimeConfigResolver =
  @MainActor (
    PaneContentRecord,
    [String: String],
    ConfigurationBootstrapResult?
  ) -> EffectiveTerminalConfiguration

@MainActor
struct TerminalConfigRuntimeBridge {
  let renderer: TerminalConfigSandwichRenderer
  private let fileManager: FileManager

  init(
    renderer: TerminalConfigSandwichRenderer = TerminalConfigSandwichRenderer(),
    fileManager: FileManager = .default
  ) {
    self.renderer = renderer
    self.fileManager = fileManager
  }

  func resolve(
    paneContent: PaneContentRecord,
    environment: [String: String],
    configuration: ConfigurationBootstrapResult?
  ) -> EffectiveTerminalConfiguration {
    guard let configuration else {
      return renderer.render(
        TerminalConfigSandwichRequest(
          importedGhosttyConfigPath: nil,
          shouldReadImportedGhosttyConfig: false,
          runtimeEnvironment: environment
        ))
    }

    let config = configuration.config
    let presence = configuration.configSourcePresence
    var overrides: [TerminalConfigOverride] = []
    var diagnostics: [TerminalConfigDiagnostic] = []
    if presence.contains("terminal.profile.global.font_family") {
      overrides.append(.fontFamily(config.terminal.global.fontFamily))
    }
    if presence.contains("terminal.profile.global.font_size") {
      overrides.append(.fontSize(config.terminal.global.fontSize))
    }
    if presence.contains("terminal.profile.global.shell_integration") {
      overrides.append(.shellIntegration(config.terminal.global.shellIntegration))
    }
    if config.terminal.perPane.enabled,
      let profileID = paneContent.terminalContext?.terminalProfileID,
      !profileID.isEmpty,
      profileID != "global",
      profileID != "default"
    {
      diagnostics.append(
        TerminalConfigDiagnostic(
          diagnosticCode: "terminal_config_unknown_profile",
          message: "Unknown terminal profile '\(profileID)'; using global terminal profile."
        ))
    }

    let importedPath = importedGhosttyConfigPath(for: config, diagnostics: &diagnostics)

    return renderer.render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: importedPath,
        shouldReadImportedGhosttyConfig: importedPath != nil,
        explicitIbudoOverrides: overrides,
        paneOverrides: [],
        runtimeEnvironment: environment,
        diagnostics: diagnostics
      ))
  }

  private func importedGhosttyConfigPath(
    for config: IbudoConfig,
    diagnostics: inout [TerminalConfigDiagnostic]
  ) -> String? {
    guard config.ghostty.readUserConfig else {
      return nil
    }

    let path = expandTilde(config.ghostty.configPath)
    guard fileManager.fileExists(atPath: path) else {
      diagnostics.append(
        TerminalConfigDiagnostic(
          diagnosticCode: "terminal_config_import_missing",
          message: "Imported Ghostty config does not exist."
        ))
      return nil
    }
    guard fileManager.isReadableFile(atPath: path) else {
      diagnostics.append(
        TerminalConfigDiagnostic(
          diagnosticCode: "terminal_config_import_unreadable",
          message: "Imported Ghostty config is not readable."
        ))
      return nil
    }
    return path
  }

  private func expandTilde(_ path: String) -> String {
    guard path == "~" || path.hasPrefix("~/") else { return path }
    return NSString(string: path).expandingTildeInPath
  }
}
