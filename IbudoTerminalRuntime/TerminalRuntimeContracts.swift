import AppKit
import CoreGraphics
import Foundation
import IbudoCore

public struct LocalTerminalLaunchRequest: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneIndex: Int
  public var requestedCWD: String
  public var environment: [String: String]
  public var profileID: String?
  public var effectiveConfiguration: EffectiveTerminalConfiguration?

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    requestedCWD: String,
    environment: [String: String] = [:],
    profileID: String? = nil,
    effectiveConfiguration: EffectiveTerminalConfiguration? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.requestedCWD = requestedCWD
    self.environment = environment
    self.profileID = profileID
    self.effectiveConfiguration = effectiveConfiguration
  }
}

public struct SSHTerminalLaunchRequest: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneIndex: Int
  public var hostIntent: SSHHostIntent
  public var argv: SSHInvocation
  public var environment: [String: String]
  public var profileID: String?
  public var effectiveConfiguration: EffectiveTerminalConfiguration?

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    hostIntent: SSHHostIntent,
    argv: SSHInvocation,
    environment: [String: String] = [:],
    profileID: String? = nil,
    effectiveConfiguration: EffectiveTerminalConfiguration? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.hostIntent = hostIntent
    self.argv = argv
    self.environment = environment
    self.profileID = profileID
    self.effectiveConfiguration = effectiveConfiguration
  }
}

public enum TerminalAdapterPrepareResult: Equatable, Sendable {
  case running(PaneContentID)
  case prepared(PaneContentID, state: TerminalRuntimeState)
  case failed(TerminalRuntimeFailure)

  public var isRunning: Bool {
    switch self {
    case .running:
      true
    case .prepared(_, let state):
      state == .running
    case .failed:
      false
    }
  }
}

public struct TerminalPrepareResult: Equatable, Sendable {
  public var handleID: PaneContentID
  public var paneContentID: PaneContentID
  public var state: TerminalRuntimeState
  public var failureCode: TerminalRuntimeFailureCode?

  public init(
    handleID: PaneContentID,
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    self.handleID = handleID
    self.paneContentID = paneContentID
    self.state = state
    self.failureCode = failureCode
  }

  public var isRunning: Bool {
    state == .running
  }
}

public struct TerminalRuntimeFailure: Equatable, Sendable {
  public var code: TerminalRuntimeFailureCode
  public var paneContentID: PaneContentID

  public init(code: TerminalRuntimeFailureCode, paneContentID: PaneContentID) {
    self.code = code
    self.paneContentID = paneContentID
  }
}

public enum TerminalRuntimeFailureCode: String, Equatable, Sendable {
  case terminalRuntimeUnavailable
  case terminalHandleMismatch
  case terminalSurfaceCreationFailed
}

public enum TerminalCloseReason: Equatable, Sendable {
  case userRequested
  case userConfirmed(ActionConfirmationID)
  case paneDestroyed
  case runtimeFailed(TerminalRuntimeFailureCode)
}

public enum TerminalClosePolicyResult: Equatable, Sendable {
  case closed(PaneContentID)
  case notRunning(PaneContentID)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(TerminalRuntimeFailure)
}

public enum TerminalPasteDeliveryResult: Equatable, Sendable {
  case delivered(PaneContentID)
  case unavailable(PaneContentID, reason: String, diagnosticCode: String)
  case failed(PaneContentID, message: String, diagnosticCode: String)
}

public struct TerminalPasteboardSnapshot: Equatable, Sendable {
  public var string: String?
  var items: [TerminalPasteboardItemSnapshot]

  public init(string: String?) {
    self.string = string
    items = []
  }

  init(string: String?, items: [TerminalPasteboardItemSnapshot]) {
    self.string = string
    self.items = items
  }
}

struct TerminalPasteboardItemSnapshot: Equatable, Sendable {
  var typeNames: [String]
  var types: [String: Data]

  static func snapshot(_ item: TerminalPasteboardItemReading) -> Self? {
    var types: [String: Data] = [:]
    for typeName in item.pasteboardTypeNames {
      guard let data = item.data(forTypeName: typeName) else {
        return nil
      }
      types[typeName] = data
    }
    return Self(typeNames: item.pasteboardTypeNames, types: types)
  }

  func restore(to item: TerminalPasteboardItemWriting) -> Bool {
    for typeName in typeNames {
      guard let data = types[typeName] else {
        return false
      }
      guard item.setData(data, forTypeName: typeName) else {
        return false
      }
    }
    return true
  }
}

protocol TerminalPasteboardItemReading {
  var pasteboardTypeNames: [String] { get }
  func data(forTypeName typeName: String) -> Data?
}

protocol TerminalPasteboardItemWriting {
  func setData(_ data: Data, forTypeName typeName: String) -> Bool
}

public enum TerminalProcessExitStatus: Equatable, Sendable {
  case exited(code: Int32)
  case signaled(signal: Int32)
  case unknown
}

public enum TerminalProcessExitReportSource: String, Equatable, Sendable {
  case runtimeStatusOnly = "runtime.status_only"
  case ghosttyChildExited = "ghostty.child_exited"
  case ghosttyCloseWithoutExitMetadata = "ghostty.close_without_exit_metadata"
}

public struct TerminalProcessExitReport: Equatable, Sendable {
  public var status: TerminalProcessExitStatus
  public var runtimeDurationNanos: UInt64?
  public var source: TerminalProcessExitReportSource

  public init(
    status: TerminalProcessExitStatus,
    runtimeDurationNanos: UInt64? = nil,
    source: TerminalProcessExitReportSource
  ) {
    self.status = status
    self.runtimeDurationNanos = runtimeDurationNanos
    self.source = source
  }

  public static func statusOnly(_ status: TerminalProcessExitStatus) -> Self {
    Self(status: status, source: .runtimeStatusOnly)
  }

  public static func ghosttyChildExited(code: Int32, runtimeMilliseconds: UInt64) -> Self {
    Self(
      status: .exited(code: code),
      runtimeDurationNanos: runtimeMilliseconds * 1_000_000,
      source: .ghosttyChildExited
    )
  }

  public static func unknown(source: TerminalProcessExitReportSource) -> Self {
    Self(status: .unknown, source: source)
  }
}

public struct TerminalCommandFinishedReport: Equatable, Sendable {
  public var exitCode: Int?
  public var durationNanos: UInt64

  public init(exitCode: Int?, durationNanos: UInt64) {
    self.exitCode = exitCode
    self.durationNanos = durationNanos
  }
}

public struct TerminalDesktopNotificationReport: Equatable, Sendable {
  public var title: String
  public var body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }
}

public enum TerminalMetadataSignal: Equatable, Sendable {
  case workingDirectory(String)
  case title(String)
  case progress(TerminalProgressMetadata)
  case desktopNotification(TerminalDesktopNotificationReport)
  case commandFinished(TerminalCommandFinishedReport)
  case shellIntegrationStatus(TerminalShellIntegrationStatus)

  public var traceName: String {
    switch self {
    case .workingDirectory:
      "working_directory"
    case .title:
      "title"
    case .progress:
      "progress"
    case .desktopNotification:
      "desktop_notification"
    case .commandFinished:
      "command_finished"
    case .shellIntegrationStatus:
      "shell_integration_status"
    }
  }

  public var isPrepareScoped: Bool {
    switch self {
    case .shellIntegrationStatus:
      true
    case .workingDirectory, .title, .progress, .desktopNotification, .commandFinished:
      false
    }
  }
}

public struct TerminalRuntimeTraceEvent: Equatable, Sendable {
  public var name: String
  public var workspaceTabID: WorkspaceTabID?
  public var paneContentID: PaneContentID
  public var requestedCWD: String?
  public var reportedCWD: String?
  public var effectiveCWD: String?
  public var state: TerminalRuntimeState
  public var failureCode: TerminalRuntimeFailureCode?
  public var configFingerprint: String?
  public var configLayerNames: [String]
  public var reloadSource: TerminalConfigReloadSource?
  public var reloadFailureDiagnosticCode: String?
  public var metadataAttributes: [String: String]

  public init(
    name: String,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID,
    requestedCWD: String? = nil,
    reportedCWD: String? = nil,
    effectiveCWD: String? = nil,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil,
    configFingerprint: String? = nil,
    configLayerNames: [String] = [],
    reloadSource: TerminalConfigReloadSource? = nil,
    reloadFailureDiagnosticCode: String? = nil,
    metadataAttributes: [String: String] = [:]
  ) {
    self.name = name
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.effectiveCWD = effectiveCWD
    self.state = state
    self.failureCode = failureCode
    self.configFingerprint = configFingerprint
    self.configLayerNames = configLayerNames
    self.reloadSource = reloadSource
    self.reloadFailureDiagnosticCode = reloadFailureDiagnosticCode
    self.metadataAttributes = metadataAttributes
  }

  public var attributes: [String: String] {
    var attributes = [
      "pane_content_id": paneContentID.rawValue,
      "terminal_state": state.rawValue,
    ]
    if let workspaceTabID {
      attributes["workspace_tab_id"] = workspaceTabID.rawValue
    }
    if let requestedCWD {
      attributes["requested_cwd"] = requestedCWD
    }
    if let reportedCWD {
      attributes["reported_cwd"] = reportedCWD
    }
    if let effectiveCWD {
      attributes["effective_cwd"] = effectiveCWD
    }
    if let reloadFailureDiagnosticCode {
      attributes["diagnostic.code"] = reloadFailureDiagnosticCode
    } else if let failureCode {
      attributes["diagnostic.code"] = failureCode.rawValue
    }
    if let configFingerprint {
      attributes["terminal_config_fingerprint"] = configFingerprint
    }
    if !configLayerNames.isEmpty {
      attributes["terminal_config_layers"] = configLayerNames.joined(separator: ",")
    }
    if let reloadSource {
      attributes["terminal_config_reload_source"] = reloadSource.rawValue
    }
    for (key, value) in metadataAttributes {
      attributes[key] = value
    }
    return attributes
  }
}

public typealias TerminalRuntimeTraceRecorder = @MainActor (TerminalRuntimeTraceEvent) -> Void
public typealias TerminalObservedFocusHandler = @MainActor (PaneContentID, Bool) -> Void
public typealias TerminalWorkingDirectoryHandler = @MainActor (PaneContentID, String) -> Void
public typealias TerminalMetadataHandler =
  @MainActor (PaneContentID, TerminalMetadataSignal) -> Void

public protocol TerminalRuntimeAdapter: AnyObject {
  @MainActor func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult
  @MainActor func hostView(for paneContentID: PaneContentID) -> NSView
  @MainActor func focus(_ paneContentID: PaneContentID)
  @MainActor func blur(_ paneContentID: PaneContentID)
  @MainActor func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat)
  @MainActor func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult
  @MainActor func destroy(_ paneContentID: PaneContentID)
  @MainActor func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot?
}

@MainActor
public protocol SSHTerminalRuntimeAdapter: AnyObject {
  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult
}

@MainActor
public protocol TerminalPasteboard: AnyObject {
  func snapshot() -> TerminalPasteboardSnapshot?
  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool
  func writeString(_ string: String) -> Bool
  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool
}

@MainActor
public protocol TerminalClipboardPasteDeliveringAdapter: AnyObject {
  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool
}

@MainActor
public protocol TerminalObservedFocusReportingAdapter: AnyObject {
  var observedFocusHandler: TerminalObservedFocusHandler? { get set }
}

@MainActor
public protocol TerminalProcessExitReportingAdapter: AnyObject {
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)? {
    get set
  }
}

@MainActor
public protocol TerminalLifecycleReportingAdapter: AnyObject {
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  {
    get set
  }
}

@MainActor
public protocol TerminalWorkingDirectoryReportingAdapter: AnyObject {
  var workingDirectoryHandler: TerminalWorkingDirectoryHandler? { get set }
}

@MainActor
public protocol TerminalMetadataReportingAdapter: AnyObject {
  var metadataHandler: TerminalMetadataHandler? { get set }
}

@MainActor
public protocol TerminalCloseCancellationAdapter: AnyObject {
  func cancelClose(_ paneContentID: PaneContentID)
}
