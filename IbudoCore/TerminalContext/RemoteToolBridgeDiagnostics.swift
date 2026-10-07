import Foundation

public enum RemoteToolBridgeDiagnosticOperation: String, Sendable, CaseIterable {
  case configure
  case registrationAdded = "registration_added"
  case contextUpdated = "context_updated"
  case registrationRemoved = "registration_removed"
  case snapshotRefreshed = "snapshot_refreshed"
  case snapshotRejected = "snapshot_rejected"
  case invalidate
  case selectTmux = "tmux_select"
  case openNvim = "nvim_open"
  case nvimComment = "nvim_comment"
}

public enum RemoteToolBridgeDiagnosticResult: String, Sendable, CaseIterable {
  case started
  case accepted
  case succeeded
  case rejected
  case unavailable
  case invalidated
}

public enum RemoteToolBridgeDiagnosticReason: String, Sendable, CaseIterable {
  case configured
  case snapshotAccepted = "snapshot_accepted"
  case malformedSnapshot = "malformed_snapshot"
  case staleSnapshot = "stale_snapshot"
  case heartbeatExpired = "heartbeat_expired"
  case ingressUnavailable = "ingress_unavailable"
  case transportLost = "transport_lost"
  case owningEnded = "owning_ended"
  case configurationFailed = "configuration_failed"
  case staleRegistration = "stale_registration"
  case unsupportedAction = "unsupported_action"
  case actionRejected = "action_rejected"
  case staleToolIdentity = "stale_tool_identity"
  case invalidToolTarget = "invalid_tool_target"
  case toolActionFailed = "tool_action_failed"
  case invalidToolMessage = "invalid_tool_message"
  case invalidToolAction = "invalid_tool_action"
  case untrustedRemotePath = "untrusted_remote_path"
  case tmuxUnavailable = "tmux_unavailable"
  case unsupportedMethod = "unsupported_method"
  case actionCompleted = "action_completed"
  case staleToolContext = "stale_tool_context"
  case invalidNvimComment = "invalid_nvim_comment"
  case nvimCommentIDCollision = "nvim_comment_id_collision"
  case acknowledgementFailed = "acknowledgement_failed"
  case deadline
  case unavailable
}

public struct RemoteToolBridgeDiagnosticEvent: Sendable, Equatable {
  public static let maximumCount = 32
  public static let maximumDurationMilliseconds = 300_000
  public let operation: RemoteToolBridgeDiagnosticOperation
  public let result: RemoteToolBridgeDiagnosticResult
  public let reason: RemoteToolBridgeDiagnosticReason?
  public let toolKind: RemoteToolKind?
  public let requestID: String?
  public let count: Int?
  public let durationMilliseconds: Int?

  public init(
    operation: RemoteToolBridgeDiagnosticOperation,
    result: RemoteToolBridgeDiagnosticResult, reason: RemoteToolBridgeDiagnosticReason? = nil,
    toolKind: RemoteToolKind? = nil, count: Int? = nil, durationMilliseconds: Int? = nil,
    requestID: String? = nil
  ) {
    self.requestID = requestID.map { String($0.prefix(128)) }
    self.operation = operation
    self.result = result
    self.reason = reason
    self.toolKind = toolKind
    self.count = count.map { min(max($0, 0), Self.maximumCount) }
    self.durationMilliseconds = durationMilliseconds.map {
      min(max($0, 0), Self.maximumDurationMilliseconds)
    }
  }

  public var attributes: [String: String] {
    var values = [
      "remote_tool_operation": operation.rawValue,
      "remote_tool_result": result.rawValue,
    ]
    if let requestID { values["request.id"] = requestID }
    if let reason { values["diagnostic.code"] = reason.rawValue }
    if let toolKind { values["remote_tool_kind"] = toolKind.rawValue }
    if let count { values["remote_tool_count"] = String(count) }
    if let durationMilliseconds { values["remote_tool_duration_ms"] = String(durationMilliseconds) }
    return values
  }
}
