import IbudoCore

public struct TerminalRuntimeDebugSnapshot: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var state: TerminalRuntimeState
  public var adapterState: TerminalRuntimeState?
  public var failureCode: TerminalRuntimeFailureCode?
  public var requestedCWD: String?
  public var environmentKeys: [String]
  public var configFingerprint: String?
  public var configLayerNames: [String]
  public var configDiagnostics: [TerminalConfigDiagnostic]

  public init(
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    adapterState: TerminalRuntimeState? = nil,
    failureCode: TerminalRuntimeFailureCode? = nil,
    requestedCWD: String? = nil,
    environmentKeys: [String] = [],
    configFingerprint: String? = nil,
    configLayerNames: [String] = [],
    configDiagnostics: [TerminalConfigDiagnostic] = []
  ) {
    self.paneContentID = paneContentID
    self.state = state
    self.adapterState = adapterState
    self.failureCode = failureCode
    self.requestedCWD = requestedCWD
    self.environmentKeys = environmentKeys
    self.configFingerprint = configFingerprint
    self.configLayerNames = configLayerNames
    self.configDiagnostics = configDiagnostics
  }
}

public enum TerminalRuntimeState: String, Equatable, Sendable {
  case recorded
  case pendingSurface = "pending_surface"
  case waitingForWindow = "waiting_for_window"
  case waitingForSize = "waiting_for_size"
  case running
  case closing
  case destroyed
  case failed
}
