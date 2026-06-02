public enum DiagnosticDomain: String, CaseIterable, Sendable {
  case config
  case keymap
  case storage
  case ssh
  case remoteHelper = "remote_helper"
  case git
  case github
  case terminal
  case fileTree = "file_tree"
  case browser
  case system
}

public enum DiagnosticSeverity: String, CaseIterable, Sendable {
  case info
  case warning
  case error
  case fatal
}

public enum RecoveryKind: String, CaseIterable, Sendable {
  case retryable
  case needsUserAction = "needs_user_action"
  case degraded
  case autoRecovered = "auto_recovered"
  case fatal
}
