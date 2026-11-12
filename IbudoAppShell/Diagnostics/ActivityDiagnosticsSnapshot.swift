import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

public enum DiagnosticsRead<Value: Equatable & Sendable>: Equatable, Sendable {
  case unknown
  case available(Value)
  case failed
}

public enum DiagnosticsServiceState: String, Sendable, CaseIterable {
  case unknown, idle, working, ready, unavailable, stale, limited, failed, ended
}

public struct ActivityDiagnosticsServices: Equatable, Sendable {
  public var workspaceCount = 0
  public var tabCount = 0
  public var terminalStates: [DiagnosticsServiceState: Int] = [:]
  public var sshProcessStates: [SSHProcessState: Int] = [:]
  public var sshCapabilityStates: [SSHRemoteCapabilityState: Int] = [:]
  public var remoteBridgeStates: [DiagnosticsServiceState: Int] = [:]
  public var registeredToolCount = 0
  public var connectionGenerationCount = 0
  public var helperSessionCount = 0
  public var fileSearchStates: [DiagnosticsServiceState: Int] = [:]
  public var gitStates: [DiagnosticsServiceState: Int] = [:]
  public var portsState: LocalPortScanStatus?
  public var portListenerCount = 0
  public var portsRefreshPending = false
  public init() {}
}

public struct ActivityDiagnosticsRestore: Equatable, Sendable {
  public enum Mode: String, Sendable { case restored, emptyDefault, disabled, recoveredDefault }
  public let mode: Mode
  public let workspaceCount: Int
  public let tabCount: Int
  public let terminalCount: Int
  public let sshTerminalCount: Int
  public enum Warning: String, Sendable {
    case unknown
    case invalidJSON = "invalid_json"
    case unsupportedVersion = "unsupported_version"
    case missingBaseWorkspace = "missing_base_workspace"
    case selectedWorkspaceMissing = "selected_workspace_missing"
    case selectedTabMissing = "selected_tab_missing"
    case missingRestorablePanes = "missing_restorable_panes"
    case workspaceMissingTabs = "workspace_missing_tabs"
    case legacyWorkspaceRecovered = "legacy_workspace_recovered"
    case missingTerminalContext = "missing_terminal_context"
    case missingSSHTerminalContext = "missing_ssh_terminal_context"
    case invalidSSHTerminalContext = "invalid_ssh_terminal_context"
    case missingFilePreviewContext = "missing_file_preview_context"
    case missingChangesContext = "missing_changes_context"
    case malformedBrowserContext = "malformed_browser_context"
    case missingBrowserContext = "missing_browser_context"
    case invalidBrowserContext = "invalid_browser_context"
    case unsupportedBrowserURL = "unsupported_browser_url"
    case unsupportedPaneKind = "unsupported_pane_kind"
    case missingLayout = "missing_layout"
    case invalidLayout = "invalid_layout"
    case layoutMissingPanes = "layout_missing_panes"
    case layoutMissingTab = "layout_missing_tab"
    case duplicateLayout = "duplicate_layout"
    case layoutTabMismatch = "layout_tab_mismatch"
    case layoutVersionMismatch = "layout_version_mismatch"
  }
  public let warnings: [Warning]
  public let warningCount: Int
  public let sshPanesWithLiveIdentity: Int
  public let sshPanesWithRegistrations: Int
  public init(
    mode: Mode, workspaceCount: Int, tabCount: Int, terminalCount: Int,
    sshTerminalCount: Int, warningCount: Int, warnings: [Warning] = [],
    sshPanesWithLiveIdentity: Int,
    sshPanesWithRegistrations: Int
  ) {
    self.mode = mode
    self.workspaceCount = workspaceCount
    self.tabCount = tabCount
    self.terminalCount = terminalCount
    self.sshTerminalCount = sshTerminalCount
    self.warningCount = warningCount
    self.warnings = Array(warnings.prefix(100))
    self.sshPanesWithLiveIdentity = sshPanesWithLiveIdentity
    self.sshPanesWithRegistrations = sshPanesWithRegistrations
  }
}

public struct ActivityDiagnosticsSnapshot: Equatable, Sendable {
  public let capturedAt: Date
  public let context: ActionContextDiagnosticsReport
  public let database: DiagnosticsRead<DatabaseDiagnosticsReport>
  public let failures: DiagnosticsRead<[FailedActivityDiagnosticsReport]>
  public let ownerRecording: DiagnosticsRead<OwnerActivityRecordingHealth>
  public let writer: RuntimeTraceWriterHealth?
  public let services: ActivityDiagnosticsServices
  public let remoteLifecycle: [RemoteToolDiagnosticHistory.Entry]
  public let restore: ActivityDiagnosticsRestore?

  public init(
    capturedAt: Date, context: ActionContextDiagnosticsReport,
    database: DiagnosticsRead<DatabaseDiagnosticsReport>,
    failures: DiagnosticsRead<[FailedActivityDiagnosticsReport]>,
    writer: RuntimeTraceWriterHealth?, services: ActivityDiagnosticsServices,
    remoteLifecycle: [RemoteToolDiagnosticHistory.Entry], restore: ActivityDiagnosticsRestore?,
    ownerRecording: DiagnosticsRead<OwnerActivityRecordingHealth> = .unknown
  ) {
    self.capturedAt = capturedAt
    self.context = context
    self.database = database
    self.failures = failures
    self.ownerRecording = ownerRecording
    self.writer = writer
    self.services = services
    self.remoteLifecycle = Array(remoteLifecycle.suffix(RemoteToolDiagnosticHistory.maximumCount))
    self.restore = restore
  }
}
