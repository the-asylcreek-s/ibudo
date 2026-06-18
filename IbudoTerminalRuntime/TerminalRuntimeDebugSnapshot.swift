import IbudoCore

public struct TerminalRuntimeMetadataSnapshot: Equatable, Sendable {
  public var progressMetadata: TerminalProgressMetadata
  public var notificationMetadata: TerminalNotificationMetadata

  public init(
    progressMetadata: TerminalProgressMetadata = TerminalProgressMetadata(),
    notificationMetadata: TerminalNotificationMetadata = TerminalNotificationMetadata()
  ) {
    self.progressMetadata = progressMetadata
    self.notificationMetadata = notificationMetadata
  }
}

public struct TerminalRuntimeDebugSnapshot: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var state: TerminalRuntimeState
  public var adapterState: TerminalRuntimeState?
  public var failureCode: TerminalRuntimeFailureCode?
  public var requestedCWD: String?
  public var reportedCWD: String?
  public var effectiveCWD: String?
  public var titleMetadata: TerminalTitleMetadata
  public var titleSource: TerminalTitleSource
  public var hasUserTitleOverride: Bool
  public var isFocused: Bool
  public var shellIntegrationStatus: TerminalShellIntegrationStatus
  public var progressMetadata: TerminalProgressMetadata
  public var notificationMetadata: TerminalNotificationMetadata
  public var lastProcessExitSource: TerminalProcessExitReportSource?
  public var lastProcessExitStatus: TerminalProcessExitStatus?
  public var lastProcessExitRuntimeDurationNanos: UInt64?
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
    reportedCWD: String? = nil,
    effectiveCWD: String? = nil,
    titleMetadata: TerminalTitleMetadata = TerminalTitleMetadata(),
    titleSource: TerminalTitleSource = .fallback,
    hasUserTitleOverride: Bool = false,
    isFocused: Bool = false,
    shellIntegrationStatus: TerminalShellIntegrationStatus = .requested,
    progressMetadata: TerminalProgressMetadata = TerminalProgressMetadata(),
    notificationMetadata: TerminalNotificationMetadata = TerminalNotificationMetadata(),
    lastProcessExitSource: TerminalProcessExitReportSource? = nil,
    lastProcessExitStatus: TerminalProcessExitStatus? = nil,
    lastProcessExitRuntimeDurationNanos: UInt64? = nil,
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
    self.reportedCWD = reportedCWD
    self.effectiveCWD = effectiveCWD
    self.titleMetadata = titleMetadata
    self.titleSource = titleSource
    self.hasUserTitleOverride = hasUserTitleOverride
    self.isFocused = isFocused
    self.shellIntegrationStatus = shellIntegrationStatus
    self.progressMetadata = progressMetadata
    self.notificationMetadata = notificationMetadata
    self.lastProcessExitSource = lastProcessExitSource
    self.lastProcessExitStatus = lastProcessExitStatus
    self.lastProcessExitRuntimeDurationNanos = lastProcessExitRuntimeDurationNanos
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
