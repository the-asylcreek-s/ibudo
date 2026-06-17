import IbudoCore

public enum TerminalConfigReloadSource: String, Equatable, Sendable {
  case explicitAction = "explicit_action"
}

public struct TerminalConfigReloadFailure: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var diagnosticCode: String
  public var message: String

  public init(paneContentID: PaneContentID, diagnosticCode: String, message: String) {
    self.paneContentID = paneContentID
    self.diagnosticCode = diagnosticCode
    self.message = message
  }
}

public enum TerminalConfigReloadResult: Equatable, Sendable {
  case applied(PaneContentID, fingerprint: String)
  case unchanged(PaneContentID, fingerprint: String)
  case skipped(PaneContentID, reason: String)
  case failed(TerminalConfigReloadFailure)

  public var failure: TerminalConfigReloadFailure? {
    if case .failed(let failure) = self {
      return failure
    }
    return nil
  }
}

@MainActor
public protocol TerminalRuntimeConfigurationReloadingAdapter: AnyObject {
  func reloadConfiguration(
    _ configuration: EffectiveTerminalConfiguration,
    for paneContentID: PaneContentID,
    source: TerminalConfigReloadSource
  ) -> TerminalConfigReloadResult
}
