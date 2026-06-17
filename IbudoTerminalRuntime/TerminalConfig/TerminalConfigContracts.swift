import Foundation

public enum TerminalConfigOverride: Equatable, Sendable {
  case fontFamily(String)
  case fontSize(Double)
  case shellIntegration(Bool)
  case custom(String, String)
}

public struct TerminalConfigDiagnostic: Equatable, Sendable {
  public var diagnosticCode: String
  public var message: String

  public init(diagnosticCode: String, message: String) {
    self.diagnosticCode = diagnosticCode
    self.message = message
  }
}

public struct TerminalConfigSandwichRequest: Equatable, Sendable {
  public var importedGhosttyConfigPath: String?
  public var shouldReadImportedGhosttyConfig: Bool
  public var explicitIbudoOverrides: [TerminalConfigOverride]
  public var paneOverrides: [TerminalConfigOverride]
  public var runtimeEnvironment: [String: String]
  public var diagnostics: [TerminalConfigDiagnostic]

  public init(
    importedGhosttyConfigPath: String?,
    shouldReadImportedGhosttyConfig: Bool,
    explicitIbudoOverrides: [TerminalConfigOverride] = [],
    paneOverrides: [TerminalConfigOverride] = [],
    runtimeEnvironment: [String: String] = [:],
    diagnostics: [TerminalConfigDiagnostic] = []
  ) {
    self.importedGhosttyConfigPath = importedGhosttyConfigPath
    self.shouldReadImportedGhosttyConfig = shouldReadImportedGhosttyConfig
    self.explicitIbudoOverrides = explicitIbudoOverrides
    self.paneOverrides = paneOverrides
    self.runtimeEnvironment = runtimeEnvironment
    self.diagnostics = diagnostics
  }
}

public struct EffectiveTerminalConfiguration: Equatable, Sendable {
  public var contents: String
  public var fingerprint: String
  public var layerNames: [String]
  public var diagnostics: [TerminalConfigDiagnostic]

  public init(
    contents: String,
    fingerprint: String,
    layerNames: [String],
    diagnostics: [TerminalConfigDiagnostic] = []
  ) {
    self.contents = contents
    self.fingerprint = fingerprint
    self.layerNames = layerNames
    self.diagnostics = diagnostics
  }
}
