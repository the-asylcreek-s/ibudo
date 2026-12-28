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
    let snapshot = request.effectiveConfiguration.map { Self.resolvedSnapshot(for: Self.configSource(for: $0)) }
    if let configuration = request.effectiveConfiguration,
      Self.isShellIntegrationDisabled(in: configuration, finalizedValue: snapshot?.shellIntegrationDisabled)
    {
      return .disabled
    }

    let shell = request.environment["SHELL"] ?? shellIntegrationProcessEnvironment["SHELL"] ?? "/bin/zsh"
    let program = snapshot?.hostConfiguration?.command?.program ?? shell
    if URL(fileURLWithPath: program).lastPathComponent == "bash" {
      return bashIntegrationStatus(program)
    }

    var environment = request.environment
    if URL(fileURLWithPath: program).lastPathComponent == "zsh" { environment["SHELL"] = program }

    // Only zsh and Bash get a script; there is nothing to miss in any other shell.
    guard Self.isZsh(base: environment, processEnvironment: shellIntegrationProcessEnvironment) else {
      return .disabled
    }

    let launchEnvironment = Self.environmentWithGhosttyShellIntegration(
      base: environment,
      resourcesURL: shellIntegrationResourcesURL,
      processEnvironment: shellIntegrationProcessEnvironment,
      fileExists: shellIntegrationFileExists
    )
    return launchEnvironment == environment ? .unavailable : .injected
  }

  private func bashIntegrationStatus(_ program: String) -> TerminalShellIntegrationStatus {
    // The server leaves macOS's own Bash 3.2 alone: it cannot load the integration.
    guard URL(fileURLWithPath: program).resolvingSymlinksInPath().path != "/bin/bash" else { return .disabled }
    // The server decides from the command's options, so the app only knows that it asked.
    let script = shellIntegrationResourcesURL?.appendingPathComponent("shell-integration/bash/ibudo.bash")
    return script.map { shellIntegrationFileExists($0.path) } == true ? .requested : .unavailable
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
    resolvedSnapshot(for: configSource(for: configuration)).hostConfiguration
  }

  /// The colours Ghostty finalizes for `configuration`, imports included.
  public static func resolveColors(
    for configuration: EffectiveTerminalConfiguration
  ) -> ResolvedTerminalColors? {
    resolvedSnapshot(for: configSource(for: configuration)).colors
  }

  /// What Ghostty resolves for one config source. Resolving needs a throwaway controller, so
  /// each source is resolved once until a reload says its imported files may have changed.
  struct ResolvedConfigurationSnapshot {
    let hostConfiguration: TerminalResolvedHostConfiguration?
    let colors: ResolvedTerminalColors?
    /// Nil when Ghostty could not load the source.
    let shellIntegrationDisabled: Bool?
  }

  private static let maxResolvedSnapshotCount = 16
  private static var resolvedSnapshots: [TerminalController.ConfigSource: ResolvedConfigurationSnapshot] = [:]
  private(set) static var resolvedSnapshotMissCount = 0

  static func resolvedSnapshot(for source: TerminalController.ConfigSource) -> ResolvedConfigurationSnapshot {
    if let cached = resolvedSnapshots[source] { return cached }
    let controller = TerminalController(configSource: source, theme: TerminalTheme())
    let snapshot = ResolvedConfigurationSnapshot(
      hostConfiguration: controller.resolvedHostConfiguration,
      colors: colors(of: controller),
      shellIntegrationDisabled: controller.lastConfigurationIssue == nil
        ? controller.isShellIntegrationDisabled : nil)
    resolvedSnapshotMissCount += 1
    if resolvedSnapshots.count >= maxResolvedSnapshotCount {
      resolvedSnapshots.removeAll(keepingCapacity: true)
    }
    resolvedSnapshots[source] = snapshot
    return snapshot
  }

  /// Imported files can change without changing a source, so a reload drops what was resolved.
  public static func invalidateResolvedConfigurationCache() {
    resolvedSnapshots.removeAll()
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

    guard isZsh(base: base, processEnvironment: processEnvironment) else {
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

  private static func isZsh(
    base: [String: String], processEnvironment: [String: String]
  ) -> Bool {
    let shellPath = base["SHELL"] ?? processEnvironment["SHELL"] ?? "/bin/zsh"
    return URL(fileURLWithPath: shellPath).lastPathComponent == "zsh"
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

extension TerminalResolvedCommand {
  /// The first word, before any shell expansion.
  fileprivate var program: String? {
    kind == "shell" ? value?.split(separator: " ").first.map(String.init) : arguments?.first
  }
}

/// The owner app's effective launch settings, published to its server as `terminal.policy.set`.
public struct TerminalOwnerLaunchPolicy: Codable, Sendable {
  public let version: Int
  public let controlSocketPath: String?
  public let shell: String
  public let command: TerminalResolvedCommand?
  public let environment: [String: String]
  public let locale: String?
  public let shellIntegration: Bool
  public let whenLastPaneExits: TerminalLastPaneExitPolicy
  public let newPanePosition: NewItemPosition
  public let newTabPosition: NewItemPosition
  /// False stops the server finding that unconfigured tool in a pane's foreground job.
  public let nvimDiscovery: Bool
  public let tmuxDiscovery: Bool
  public let programs: [TerminalProgram]
  public let scrollbackLimit: UInt
  public let scrollbackLimitLines: UInt?
}

extension GhosttyTerminalRuntimeAdapter {
  public static func ownerLaunchPolicy(
    for configuration: EffectiveTerminalConfiguration,
    whenLastPaneExits: TerminalLastPaneExitPolicy,
    newPanePosition: NewItemPosition = .end,
    newTabPosition: NewItemPosition = .end,
    nvimDiscovery: Bool = true,
    tmuxDiscovery: Bool = true,
    programs: [TerminalProgram] = [],
    controlSocketPath: String? = nil
  ) -> TerminalOwnerLaunchPolicy? {
    let snapshot = resolvedSnapshot(for: configSource(for: configuration))
    guard let resolved = snapshot.hostConfiguration else { return nil }
    let finalizedValue = snapshot.shellIntegrationDisabled
    let shell = resolved.environment["SHELL"] ?? ProcessInfo.processInfo.environment["SHELL"] ?? ""
    return TerminalOwnerLaunchPolicy(
      version: 1,
      controlSocketPath: controlSocketPath,
      shell: shell.isEmpty ? "/bin/sh" : shell,
      command: resolved.command,
      environment: resolved.environment,
      locale: getenv("LANG").map { String(cString: $0) },
      shellIntegration: !isShellIntegrationDisabled(in: configuration, finalizedValue: finalizedValue),
      whenLastPaneExits: whenLastPaneExits,
      newPanePosition: newPanePosition,
      newTabPosition: newTabPosition,
      nvimDiscovery: nvimDiscovery,
      tmuxDiscovery: tmuxDiscovery,
      programs: programs,
      scrollbackLimit: resolved.scrollbackLimit,
      scrollbackLimitLines: resolved.scrollbackLimitLines)
  }
}
