import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

typealias TerminalRuntimeConfigResolver =
  @MainActor (ConfigurationBootstrapResult?) -> EffectiveTerminalConfiguration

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

  func ownerPolicy(
    configuration: ConfigurationBootstrapResult?,
    controlSocketPath: String? = nil
  ) throws -> TerminalOwnerLaunchPolicy {
    let effective = resolve(configuration: configuration)
    guard
      let policy = GhosttyTerminalRuntimeAdapter.ownerLaunchPolicy(
        for: effective,
        whenLastPaneExits: configuration?.config.terminal.whenLastPaneExits ?? .default,
        newPanePosition: configuration?.config.terminal.newPanePosition ?? .default,
        newTabPosition: configuration?.config.terminal.newTabPosition ?? .default,
        nvimDiscovery: configuration?.config.terminal.nvimDiscovery ?? true,
        tmuxDiscovery: configuration?.config.terminal.tmuxDiscovery ?? true,
        programs: configuration?.config.terminal.programs ?? [],
        controlSocketPath: controlSocketPath)
    else { throw ServerServiceError.invalidResponse }
    return policy
  }

  /// One Activity warning for the Ghostty lines libghostty skipped in the imported config.
  func importWarningActivity(
    configuration: ConfigurationBootstrapResult?
  ) -> ActivityEventDraft? {
    let effective = resolve(configuration: configuration)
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
        "Ghostty config has \(warnings.count) problem\(warnings.count == 1 ? "" : "s"); ibùdó skipped those lines",
      message: message.joined(separator: "\n"),
      diagnosticCode: "terminal_config_import_warning",
      recovery: .degraded,
      metadata: ["source_path": .string(expandTilde(configuration.config.ghostty.configPath))]
    )
  }

  func publishOwnerPolicy(
    configuration: ConfigurationBootstrapResult?,
    controlSocketPath: String? = nil,
    unlessEqualTo last: Data? = nil,
    to service: ServerSessionService
  ) async throws -> Data {
    let policy = try ownerPolicy(configuration: configuration, controlSocketPath: controlSocketPath)
    let encoded = try Self.encode(policy)
    guard encoded != last else { return encoded }
    let _: ServerServiceResult<PolicyReceipt> = try await service.client.executeForLocalOwner(
      method: "terminal.policy.set", payload: policy, identity: service.identity)
    return encoded
  }

  /// Stable bytes, so equal policies compare equal.
  nonisolated static func encode(_ policy: TerminalOwnerLaunchPolicy) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(policy)
  }

  /// Canonical bytes of the server's persisted `terminal-policy.json`, or nil if absent,
  /// unreadable, or incompatible with the current policy schema.
  nonisolated static func readPersistedPolicy(at url: URL) -> Data? {
    guard let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(TerminalOwnerLaunchPolicy.self, from: data),
      decoded.version == 1
    else { return nil }
    return try? encode(decoded)
  }

  private struct PolicyReceipt: Decodable, Sendable {}

  func resolve(
    configuration: ConfigurationBootstrapResult?
  ) -> EffectiveTerminalConfiguration {
    guard let configuration else {
      return renderer.render(
        TerminalConfigSandwichRequest(
          importedGhosttyConfigPath: nil,
          shouldReadImportedGhosttyConfig: false
        ))
    }

    let config = configuration.config
    let presence = configuration.configSourcePresence
    var overrides: [TerminalConfigOverride] = []
    var diagnostics: [TerminalConfigDiagnostic] = []
    if presence.contains("terminal.profile.global.shell_integration") {
      overrides.append(.shellIntegration(config.terminal.global.shellIntegration))
    }

    let importedPath = importedGhosttyConfigPath(for: config, diagnostics: &diagnostics)

    return renderer.render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: importedPath,
        shouldReadImportedGhosttyConfig: importedPath != nil,
        explicitIbudoOverrides: overrides,
        appearanceOverrides: appearanceOverrides(),
        paneOverrides: [],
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
