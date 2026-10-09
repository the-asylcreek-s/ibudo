public enum ActivityDiagnosticsFailure: String, Sendable {
  case databaseRead = "diagnostics_database_read_failed"
  case failureRead = "diagnostics_failure_read_failed"
  case copy = "diagnostics_copy_failed"
}
