import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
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
    return resolve(
      profileID: paneContent.terminalContext?.terminalProfileID,
      environment: environment, configuration: configuration)
  }

  func ownerPolicy(
    configuration: ConfigurationBootstrapResult?,
    whenLastPaneExits: TerminalLastPaneExitPolicy? = nil,
    controlSocketPath: String? = nil
  ) throws -> TerminalOwnerLaunchPolicy {
    let effective = resolve(profileID: nil, environment: [:], configuration: configuration)
    guard
      let policy = GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
        for: effective,
        whenLastPaneExits: whenLastPaneExits ?? configuration?.config.terminal.whenLastPaneExits ?? .default,
        newPanePosition: configuration?.config.terminal.newPanePosition ?? .default,
        newTabPosition: configuration?.config.terminal.newTabPosition ?? .default,
        nvimDiscovery: configuration?.config.terminal.nvimDiscovery ?? true,
        tmuxDiscovery: configuration?.config.terminal.tmuxDiscovery ?? true,
        controlSocketPath: controlSocketPath)
    else { throw ServerServiceError.invalidResponse }
    return policy
  }

  /// One Activity warning for the Ghostty lines libghostty skipped in the imported config.
  func importWarningActivity(
    configuration: ConfigurationBootstrapResult?
  ) -> ActivityEventDraft? {
    let effective = resolve(profileID: nil, environment: [:], configuration: configuration)
    guard effective.layerNames.contains("imported_ghostty"), let configuration else { return nil }
    let warnings = GhosttyTerminalRuntimeAdapter.importWarnings(for: effective)
    guard !warnings.isEmpty else { return nil }

    // Ghostty's "invalid value" messages repeat the value from the config.
    let redaction = SensitiveDataRedaction()
    let message = warnings.map { redaction.sanitizeNotificationText($0.message) }
    return ActivityEventDraft(
      category: .config,
      eventType: "terminal.config.import_warning",
      severity: .warning,
      status: .succeeded,
      summary:
        "Ghostty config has \(warnings.count) problem\(warnings.count == 1 ? "" : "s"); Ibudo skipped those lines",
      message: message.joined(separator: "\n"),
      diagnosticCode: "terminal_config_import_warning",
      recovery: .degraded,
      metadata: ["source_path": .string(expandTilde(configuration.config.ghostty.configPath))]
    )
  }

  func publishOwnerPolicy(
    configuration: ConfigurationBootstrapResult?,
    whenLastPaneExits: TerminalLastPaneExitPolicy? = nil,
    controlSocketPath: String? = nil,
    unlessEqualTo last: Data? = nil,
    to service: ServerSessionService
  ) async throws -> Data {
    let policy = try ownerPolicy(
      configuration: configuration, whenLastPaneExits: whenLastPaneExits,
      controlSocketPath: controlSocketPath)
    let encoded = try Self.encode(policy)
    guard encoded != last else { return encoded }
    let _: ServerServiceResult<PolicyReceipt> = try await service.client.execute(
      method: "terminal.policy.set", payload: policy, identity: service.identity)
    return encoded
  }

  /// Stable bytes, so equal policies compare equal.
  static func encode(_ policy: TerminalOwnerLaunchPolicy) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(policy)
  }

  private struct PolicyReceipt: Decodable, Sendable {}

  private func resolve(
    profileID: String?, environment: [String: String], configuration: ConfigurationBootstrapResult?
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
    if presence.contains("terminal.profile.global.shell_integration") {
      overrides.append(.shellIntegration(config.terminal.global.shellIntegration))
    }
    if config.terminal.perPane.enabled,
      let profileID,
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
        appearanceOverrides: appearanceOverrides(),
        paneOverrides: [],
        runtimeEnvironment: environment,
        diagnostics: diagnostics
      ))
  }

  func importedGhosttyConfigPath(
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
