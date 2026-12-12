import Foundation
import GhosttyTerminal
import IbudoCore

enum GhosttyLaunchEnvironment {
  static func sanitized(_ environment: [String: String]) -> [String: String] {
    environment.reduce(into: [String: String]()) { result, pair in
      guard canRenderKey(pair.key), canRenderValue(pair.value) else {
        return
      }
      result[pair.key] = pair.value
    }
  }

  static func terminalConfiguration(for environment: [String: String]) -> TerminalConfiguration {
    let pairs = sanitized(environment).sorted { lhs, rhs in
      lhs.key < rhs.key
    }

    return TerminalConfiguration { builder in
      for pair in pairs {
        builder.withCustom("env", "\(pair.key)=\(pair.value)")
      }
    }
  }

  static func renderedConfiguration(for environment: [String: String]) -> String {
    terminalConfiguration(for: environment).rendered
  }

  private static func canRenderKey(_ key: String) -> Bool {
    !key.isEmpty && !key.contains("=") && !containsConfigTerminator(key)
  }

  private static func canRenderValue(_ value: String) -> Bool {
    !containsConfigTerminator(value)
  }

  private static func containsConfigTerminator(_ value: String) -> Bool {
    value.unicodeScalars.contains { scalar in
      scalar.value == 0 || scalar.value == 10 || scalar.value == 13
    }
  }
}

extension GhosttyTerminalRuntimeAdapter {
  internal func launchConfiguration(
    _ configuration: EffectiveTerminalConfiguration?,
    baseEnvironment: [String: String],
    launchEnvironment: [String: String]
  ) -> EffectiveTerminalConfiguration {
    guard let configuration else {
      return EffectiveTerminalConfiguration(
        contents: GhosttyLaunchEnvironment.terminalConfiguration(for: launchEnvironment).rendered,
        fingerprint: "environment-only",
        layerNames: ["runtime_overrides"]
      )
    }

    return configRenderer.appendingRuntimeEnvironment(
      adapterRuntimeEnvironment(
        baseEnvironment: baseEnvironment, launchEnvironment: launchEnvironment),
      to: configuration,
      layerName: "runtime_shell_integration"
    )
  }

  internal func shellIntegrationStatus(
    for request: LocalTerminalLaunchRequest
  ) -> TerminalShellIntegrationStatus {
    if let configuration = request.effectiveConfiguration,
      Self.isShellIntegrationDisabled(
        in: configuration,
        finalizedValue: TerminalController.isShellIntegrationDisabled(for: Self.configSource(for: configuration)))
    {
      return .disabled
    }

    let launchEnvironment = Self.environmentWithGhosttyShellIntegration(
      base: request.environment,
      resourcesURL: shellIntegrationResourcesURL,
      processEnvironment: shellIntegrationProcessEnvironment,
      fileExists: shellIntegrationFileExists
    )
    return launchEnvironment == request.environment ? .unavailable : .injected
  }

  private static func isShellIntegrationDisabled(
    in configuration: EffectiveTerminalConfiguration,
    finalizedValue: Bool?
  ) -> Bool {
    finalizedValue ?? (TerminalShellIntegrationConfigScanner.explicitStatus(in: configuration) == .disabled)
  }

  internal func configurationWithAdapterEnvironment(
    _ configuration: EffectiveTerminalConfiguration,
    handle: GhosttyTerminalHandle
  ) -> EffectiveTerminalConfiguration {
    configRenderer.appendingRuntimeEnvironment(
      adapterRuntimeEnvironment(
        baseEnvironment: handle.baseEnvironment,
        launchEnvironment: handle.environment
      ),
      to: configuration,
      layerName: "runtime_shell_integration"
    )
  }

  public static func resolveHostConfiguration(
    for configuration: EffectiveTerminalConfiguration
  ) -> TerminalResolvedHostConfiguration? {
    TerminalController(configSource: configSource(for: configuration), theme: TerminalTheme())
      .resolvedHostConfiguration
  }

  /// The colours Ghostty finalizes for `configuration`, imports included.
  public static func resolveColors(
    for configuration: EffectiveTerminalConfiguration
  ) -> ResolvedTerminalColors? {
    colors(of: TerminalController(configSource: configSource(for: configuration), theme: TerminalTheme()))
  }

  /// Where Ghostty resolves `theme = <name>` for its built-in themes.
  public static var builtInThemesDirectory: URL? {
    GhosttyRuntimeResources.directoryURL?.appendingPathComponent("themes", isDirectory: true)
  }

  /// Ghostty's built-in colours: an empty config. libghostty-spm never reads the user's own files.
  public static let defaultColors: ResolvedTerminalColors? = colors(
    of: TerminalController(configSource: .none, theme: TerminalTheme()))

  private static func colors(of controller: TerminalController) -> ResolvedTerminalColors? {
    controller.resolvedAppearance.flatMap {
      ResolvedTerminalColors(colors: $0.colors, palette: $0.palette)
    }
  }

  /// The diagnostics libghostty raises for the imported Ghostty config of `configuration`.
  public static func importWarnings(
    for configuration: EffectiveTerminalConfiguration
  ) -> [TerminalConfigDiagnostic] {
    (TerminalController.configurationWarnings(for: configSource(for: configuration)) ?? [])
      .map(importWarning)
  }

  private static func importWarning(_ message: String) -> TerminalConfigDiagnostic {
    TerminalConfigDiagnostic(diagnosticCode: "terminal_config_import_warning", message: message)
  }

  /// The configuration with the warnings libghostty raised for the imported Ghostty config.
  internal func withImportWarnings(
    _ configuration: EffectiveTerminalConfiguration,
    controller: TerminalController
  ) -> EffectiveTerminalConfiguration {
    var configuration = configuration
    configuration.diagnostics += controller.configurationWarnings.map(Self.importWarning)
    return configuration
  }

  internal static func configSource(
    for configuration: EffectiveTerminalConfiguration
  ) -> TerminalController.ConfigSource {
    guard configuration.usesRecursiveConfigSandwich else {
      return .generated(configuration.contents)
    }
    return .generatedSandwich(
      preRecursive: configuration.preRecursiveContents,
      postRecursive: configuration.postRecursiveContents
    )
  }

  internal func adapterRuntimeEnvironment(
    baseEnvironment: [String: String],
    launchEnvironment: [String: String]
  ) -> [String: String] {
    launchEnvironment.filter { key, value in
      baseEnvironment[key] != value
    }
  }

  internal func acceptedInitialConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    viewState: TerminalViewState
  ) -> EffectiveTerminalConfiguration {
    let expectedContents = configuration.contents.trimmingCharacters(in: .whitespacesAndNewlines)
    guard viewState.renderedConfig.contains(expectedContents) else {
      return configRenderer.replacingContents(
        viewState.renderedConfig,
        of: configuration,
        layerName: "runtime_fallback",
        diagnostics: [
          TerminalConfigDiagnostic(
            diagnosticCode: "terminal_config_runtime_rejected",
            message: "Terminal runtime rejected generated configuration during launch."
          )
        ]
      )
    }

    return withImportWarnings(configuration, controller: viewState.controller)
  }

  internal static func ghosttyNeedsCloseConfirmation(
    paneContentID _: PaneContentID,
    view: TerminalView
  ) -> Bool {
    view.needsConfirmQuit
  }

  static func environmentWithGhosttyShellIntegration(
    base: [String: String],
    resourcesURL: URL? = Bundle.main.resourceURL,
    processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
  ) -> [String: String] {
    guard let resourcesURL else {
      return base
    }

    let zshDirectory =
      resourcesURL
      .appendingPathComponent("shell-integration", isDirectory: true)
      .appendingPathComponent("zsh", isDirectory: true)
    let bootstrapPath = zshDirectory.appendingPathComponent(".zshenv").path
    guard fileExists(bootstrapPath) else {
      return base
    }

    let shellPath = base["SHELL"] ?? processEnvironment["SHELL"] ?? "/bin/zsh"
    guard URL(fileURLWithPath: shellPath).lastPathComponent == "zsh" else {
      return base
    }

    var environment = base
    environment["GHOSTTY_RESOURCES_DIR"] = resourcesURL.path
    let originalZdotdir = base["ZDOTDIR"] ?? processEnvironment["ZDOTDIR"]
    if let originalZdotdir, !originalZdotdir.isEmpty, originalZdotdir != zshDirectory.path {
      environment["GHOSTTY_ZSH_ZDOTDIR"] = originalZdotdir
    }
    environment["ZDOTDIR"] = zshDirectory.path
    return environment
  }

  internal static func closeConfirmationPrompt(
    for paneContentID: PaneContentID
  ) -> ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: "terminal-close-\(paneContentID.rawValue)",
      title: "Close Terminal?",
      message: "This terminal is still running.",
      destructive: true
    )
  }
}

/// The owner app's effective launch settings, published to its server as `terminal.policy.set`.
public struct TerminalOwnerLaunchPolicy: Encodable, Sendable {
  public let version = 1
  public let controlSocketPath: String?
  public let shell: String
  public let command: TerminalResolvedCommand?
  public let environment: [String: String]
  public let locale: String?
  public let shellIntegration: Bool
  public let whenLastPaneExits: TerminalLastPaneExitPolicy
  public let newPanePosition: NewItemPosition
  public let newTabPosition: NewItemPosition
  public let scrollbackLimit: UInt
  public let scrollbackLimitLines: UInt?
  /// The owner's resolved theme; the server answers program colour queries with it.
  public let appearance: TerminalResolvedAppearance?
}

extension GhosttyTerminalRuntimeAdapter {
  public static func ownerLaunchPolicy(
    for configuration: EffectiveTerminalConfiguration,
    whenLastPaneExits: TerminalLastPaneExitPolicy,
    newPanePosition: NewItemPosition = .end,
    newTabPosition: NewItemPosition = .end,
    controlSocketPath: String? = nil
  ) -> TerminalOwnerLaunchPolicy? {
    let controller = TerminalController(configSource: configSource(for: configuration), theme: TerminalTheme())
    guard let resolved = controller.resolvedHostConfiguration else { return nil }
    let finalizedValue = controller.lastConfigurationIssue == nil ? controller.isShellIntegrationDisabled : nil
    let shell = resolved.environment["SHELL"] ?? ProcessInfo.processInfo.environment["SHELL"] ?? ""
    return TerminalOwnerLaunchPolicy(
      controlSocketPath: controlSocketPath,
      shell: shell.isEmpty ? "/bin/sh" : shell,
      command: resolved.command,
      environment: resolved.environment,
      locale: getenv("LANG").map { String(cString: $0) },
      shellIntegration: !isShellIntegrationDisabled(in: configuration, finalizedValue: finalizedValue),
      whenLastPaneExits: whenLastPaneExits,
      newPanePosition: newPanePosition,
      newTabPosition: newTabPosition,
      scrollbackLimit: resolved.scrollbackLimit,
      scrollbackLimitLines: resolved.scrollbackLimitLines,
      appearance: controller.resolvedAppearance)
  }
}
