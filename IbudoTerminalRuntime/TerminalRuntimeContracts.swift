import AppKit
import CoreGraphics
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

public struct TerminalRuntimeTraceEvent: Equatable, Sendable {
  public var name: String
  public var workspaceTabID: WorkspaceTabID?
  public var paneContentID: PaneContentID
  public var requestedCWD: String?
  public var state: TerminalRuntimeState
  public var failureCode: TerminalRuntimeFailureCode?
  public var configFingerprint: String?
  public var configLayerNames: [String]
  public var reloadSource: TerminalConfigReloadSource?
  public var reloadFailureDiagnosticCode: String?

  public init(
    name: String,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID,
    requestedCWD: String? = nil,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil,
    configFingerprint: String? = nil,
    configLayerNames: [String] = [],
    reloadSource: TerminalConfigReloadSource? = nil,
    reloadFailureDiagnosticCode: String? = nil
  ) {
    self.name = name
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.requestedCWD = requestedCWD
    self.state = state
    self.failureCode = failureCode
    self.configFingerprint = configFingerprint
    self.configLayerNames = configLayerNames
    self.reloadSource = reloadSource
    self.reloadFailureDiagnosticCode = reloadFailureDiagnosticCode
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
    return attributes
  }
}

public typealias TerminalRuntimeTraceRecorder = @MainActor (TerminalRuntimeTraceEvent) -> Void
public typealias TerminalObservedFocusHandler = @MainActor (PaneContentID, Bool) -> Void
public typealias TerminalWorkingDirectoryHandler = @MainActor (PaneContentID, String) -> Void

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
public protocol TerminalCloseCancellationAdapter: AnyObject {
  func cancelClose(_ paneContentID: PaneContentID)
}
