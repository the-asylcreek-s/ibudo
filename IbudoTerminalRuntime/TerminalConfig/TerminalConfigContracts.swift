import Foundation

public enum TerminalConfigOverride: Equatable, Sendable {
  case fontFamily(String)
  case fontSize(Double)
  /// Variable-font weight axis, 100...900.
  case fontWeight(Int)
  /// A named face of the font family, like "Italic".
  case fontStyle(String)
  case shellIntegration(Bool)
  // Theme colours, each `#rrggbb`.
  case background(String)
  case foreground(String)
  case cursorColor(String)
  case cursorText(String)
  case selectionBackground(String)
  case selectionForeground(String)
  case palette(Int, String)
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
  /// Theme-derived overrides (fonts, colours), rendered after the user's TOML overrides.
  public var appearanceOverrides: [TerminalConfigOverride]
  public var paneOverrides: [TerminalConfigOverride]
  public var runtimeEnvironment: [String: String]
  public var diagnostics: [TerminalConfigDiagnostic]

  public init(
    importedGhosttyConfigPath: String?,
    shouldReadImportedGhosttyConfig: Bool,
    explicitIbudoOverrides: [TerminalConfigOverride] = [],
    appearanceOverrides: [TerminalConfigOverride] = [],
    paneOverrides: [TerminalConfigOverride] = [],
    runtimeEnvironment: [String: String] = [:],
    diagnostics: [TerminalConfigDiagnostic] = []
  ) {
    self.importedGhosttyConfigPath = importedGhosttyConfigPath
    self.shouldReadImportedGhosttyConfig = shouldReadImportedGhosttyConfig
    self.explicitIbudoOverrides = explicitIbudoOverrides
    self.appearanceOverrides = appearanceOverrides
    self.paneOverrides = paneOverrides
    self.runtimeEnvironment = runtimeEnvironment
    self.diagnostics = diagnostics
  }
}

public struct EffectiveTerminalConfiguration: Equatable, Sendable {
  public var contents: String
  public var preRecursiveContents: String
  public var postRecursiveContents: String
  public var usesRecursiveConfigSandwich: Bool {
    preRecursiveContents != contents || !postRecursiveContents.isEmpty
  }
  public var fingerprint: String
  public var layerNames: [String]
  public var diagnostics: [TerminalConfigDiagnostic]

  public init(
    contents: String,
    fingerprint: String,
    layerNames: [String],
    preRecursiveContents: String? = nil,
    postRecursiveContents: String? = nil,
    diagnostics: [TerminalConfigDiagnostic] = []
  ) {
    self.contents = contents
    self.preRecursiveContents = preRecursiveContents ?? contents
    self.postRecursiveContents = postRecursiveContents ?? ""
    self.fingerprint = fingerprint
    self.layerNames = layerNames
    self.diagnostics = diagnostics
  }
}
