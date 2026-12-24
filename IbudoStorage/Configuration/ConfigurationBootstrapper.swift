import Foundation
import IbudoCore

public struct ConfigurationBootstrapResult: Equatable, Sendable {
  public let config: IbudoConfig
  public let configSourcePresence: ConfigurationSourcePresence
  public let unknownKeys: [String]
  public let keymap: IbudoKeymap
  public let paths: ConfigurationPaths
  public let createdFiles: Set<ConfigurationTemplateFile>
  public let configState: ConfigurationLoadState
  public let keymapState: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]

  public init(
    config: IbudoConfig,
    configSourcePresence: ConfigurationSourcePresence = .init(),
    unknownKeys: [String] = [],
    keymap: IbudoKeymap,
    paths: ConfigurationPaths,
    createdFiles: Set<ConfigurationTemplateFile>,
    configState: ConfigurationLoadState,
    keymapState: ConfigurationLoadState,
    diagnostics: [ConfigurationDiagnostic]
  ) {
    self.config = config
    self.configSourcePresence = configSourcePresence
    self.unknownKeys = unknownKeys
    self.keymap = keymap
    self.paths = paths
    self.createdFiles = createdFiles
    self.configState = configState
    self.keymapState = keymapState
    self.diagnostics = diagnostics
  }

  public func replacingDiagnostics(_ diagnostics: [ConfigurationDiagnostic]) -> Self {
    Self(
      config: config, configSourcePresence: configSourcePresence, unknownKeys: unknownKeys,
      keymap: keymap, paths: paths, createdFiles: createdFiles, configState: configState,
      keymapState: keymapState, diagnostics: diagnostics)
  }
}

public struct ConfigurationBootstrapper {
  private let pathResolver: ConfigurationPathResolver
  private let templateWriter: ConfigurationTemplateWriter
  private let configLoader: IbudoConfigLoader
  private let keymapLoader: IbudoKeymapLoader

  public init(
    pathResolver: ConfigurationPathResolver = .production(),
    templateWriter: ConfigurationTemplateWriter = ConfigurationTemplateWriter(),
    configLoader: IbudoConfigLoader = IbudoConfigLoader(),
    keymapLoader: IbudoKeymapLoader = IbudoKeymapLoader()
  ) {
    self.pathResolver = pathResolver
    self.templateWriter = templateWriter
    self.configLoader = configLoader
    self.keymapLoader = keymapLoader
  }

  public func bootstrap() throws -> ConfigurationBootstrapResult {
    let paths = try pathResolver.paths()
    let templateResult: ConfigurationTemplateWriteResult
    let templateDiagnostics: [ConfigurationDiagnostic]

    do {
      templateResult = try templateWriter.writeMissingTemplates(paths: paths)
      templateDiagnostics = []
    } catch let error as ConfigurationTemplateWriteError {
      templateResult = error.result
      templateDiagnostics = Self.templateWriteDiagnostics(
        paths: paths, failedFiles: error.failedFiles)
    } catch {
      templateResult = ConfigurationTemplateWriteResult(createdFiles: [])
      templateDiagnostics = Self.templateWriteDiagnostics(
        paths: paths, failedFiles: [.config, .keymap])
    }

    let configResult = configLoader.loadConfig(from: paths.configURL)
    let keymapResult = keymapLoader.loadKeymap(from: paths.keymapURL)

    return ConfigurationBootstrapResult(
      config: configResult.config,
      configSourcePresence: configResult.sourcePresence,
      unknownKeys: configResult.unknownKeys,
      keymap: keymapResult.keymap,
      paths: paths,
      createdFiles: templateResult.createdFiles,
      configState: configResult.state,
      keymapState: keymapResult.state,
      diagnostics: templateDiagnostics + configResult.diagnostics + keymapResult.diagnostics
    )
  }

  public func reload(previousValid: ConfigurationBootstrapResult) throws
    -> ConfigurationBootstrapResult
  {
    let paths = try pathResolver.paths()
    let configResult = configLoader.loadConfig(from: paths.configURL)
    let keymapResult = keymapLoader.loadKeymap(from: paths.keymapURL)

    return ConfigurationBootstrapResult(
      config: reloadValue(
        current: configResult.config,
        previous: previousValid.config,
        state: configResult.state,
        diagnostics: configResult.diagnostics
      ),
      configSourcePresence: reloadValue(
        current: configResult.sourcePresence,
        previous: previousValid.configSourcePresence,
        state: configResult.state,
        diagnostics: configResult.diagnostics
      ),
      unknownKeys: reloadValue(
        current: configResult.unknownKeys,
        previous: previousValid.unknownKeys,
        state: configResult.state,
        diagnostics: configResult.diagnostics
      ),
      keymap: reloadValue(
        current: keymapResult.keymap,
        previous: previousValid.keymap,
        state: keymapResult.state,
        diagnostics: keymapResult.diagnostics
      ),
      paths: paths,
      createdFiles: [],
      configState: configResult.state,
      keymapState: keymapResult.state,
      diagnostics: configResult.diagnostics + keymapResult.diagnostics
    )
  }

  private func reloadValue<Value>(
    current: Value,
    previous: Value,
    state: ConfigurationLoadState,
    diagnostics: [ConfigurationDiagnostic]
  ) -> Value {
    switch state {
    case .loaded:
      return current
    case .defaulted:
      return diagnostics.isEmpty ? current : previous
    }
  }

  private static func templateWriteDiagnostics(
    paths: ConfigurationPaths,
    failedFiles: Set<ConfigurationTemplateFile>
  ) -> [ConfigurationDiagnostic] {
    var diagnostics: [ConfigurationDiagnostic] = []

    if failedFiles.contains(.config) {
      diagnostics.append(
        ConfigurationDiagnostic(
          domain: .config,
          severity: .error,
          recovery: .needsUserAction,
          sourcePath: paths.configURL.path,
          location: nil,
          summary: "Unable to write starter configuration file"
        )
      )
    }

    if failedFiles.contains(.keymap) {
      diagnostics.append(
        ConfigurationDiagnostic(
          domain: .keymap,
          severity: .error,
          recovery: .needsUserAction,
          sourcePath: paths.keymapURL.path,
          location: nil,
          summary: "Unable to write starter keymap file"
        )
      )
    }

    return diagnostics
  }
}
