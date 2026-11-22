import Foundation

public struct FailedActivityDiagnosticsReport: Equatable, Sendable {
  public static let maximumCount = 50
  public let occurredAt: Date
  public let category: ActivityEventCategory
  public let severity: ActivityEventSeverity
  public let status: ActivityEventStatus
  public let attentionState: ActivityAttentionState
  public let diagnosticCode: String?

  public init(event: ActivityEventRecord) {
    occurredAt = event.draft.occurredAt
    category = event.draft.category
    severity = event.draft.severity
    status = event.draft.status
    attentionState = event.draft.attentionState
    // Only exact, owned enum values may cross this boundary. Action IDs are omitted.
    let code = event.draft.diagnosticCode
    diagnosticCode = code.flatMap { value in
      if ActivityDiagnosticsFailure(rawValue: value) != nil
        || SSHRemoteCapabilityDiagnostic(rawValue: value) != nil
        || RemoteToolBridgeDiagnosticReason(rawValue: value) != nil
        || NvimTerminalContextDiagnosticCode(rawValue: value) != nil
      {
        return value
      }
      return nil
    }
  }
}

public enum DiagnosticDatabaseRecoveryState: String, Equatable, Sendable {
  case opened
  case recovered
}

public struct DatabaseDiagnosticsReport: Equatable, Sendable {
  public let schemaVersion: Int
  public let appliedMigrationVersions: [Int]
  /// Nil means the bootstrap migration plan was not supplied.
  public let pendingMigrationVersions: [Int]?
  public let rowCounts: [String: Int]
  public let recoveryState: DiagnosticDatabaseRecoveryState

  public init(
    schemaVersion: Int, appliedMigrationVersions: [Int], pendingMigrationVersions: [Int]? = nil,
    rowCounts: [String: Int], recoveryState: DiagnosticDatabaseRecoveryState
  ) {
    self.schemaVersion = schemaVersion
    self.appliedMigrationVersions = Array(appliedMigrationVersions.prefix(256))
    self.pendingMigrationVersions = pendingMigrationVersions.map { Array($0.prefix(256)) }
    self.rowCounts = rowCounts.filter { Self.knownTables.contains($0.key) }
    self.recoveryState = recoveryState
  }

  public static let knownTables = [
    "schema_migrations", "storage_recovery_events", "session_windows", "session_workspaces",
    "session_workspace_tabs", "session_pane_tabs", "session_layout_snapshots", "snippets",
    "activity_events", "notification_records", "command_usage", "recent_locations",
    "git_repo_cache", "github_cache", "file_tree_index", "search_records", "ssh_profiles",
    "ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_credential_links",
    "ssh_profile_set_env", "ssh_profile_provenance_spans", "ssh_credentials",
    "ssh_credential_pending_deletions",
  ]
}

/// Recording health of the shared owner, separate from the GUI trace writer.
public struct OwnerActivityRecordingHealth: Equatable, Sendable {
  public enum FailureCode: String, Sendable {
    case activityConflict = "activity_conflict"
    case activityInvalid = "activity_invalid"
    case recordTooLarge = "activity_record_too_large"
    case storageBootstrapRequired = "storage_bootstrap_required"
    case cancelled, timeout
    case storageUnavailable = "storage_unavailable"
    case unknown
  }
  public let failureCount: UInt64
  public let lastFailure: FailureCode?
  public let pendingCount: UInt64
  public let droppedCount: UInt64
  public let traceFailureCount: UInt64

  public init(
    failureCount: UInt64, lastFailure: FailureCode?, pendingCount: UInt64,
    droppedCount: UInt64, traceFailureCount: UInt64
  ) {
    self.failureCount = failureCount
    self.lastFailure = lastFailure
    self.pendingCount = pendingCount
    self.droppedCount = droppedCount
    self.traceFailureCount = traceFailureCount
  }
}
