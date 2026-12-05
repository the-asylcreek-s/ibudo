import Foundation
import IbudoCore

public struct ServerServiceFailure: Sendable {
  public let method: String
  public let requestID: String
  public let code: String
  public let owner: ServerIdentity?
  public let startedAt: Date
  public let endedAt: Date

  init(method: String, requestID: String, error: Error, owner: ServerIdentity?, startedAt: Date) {
    self.method = Self.methods.contains(method) ? method : "other"
    self.requestID = requestID
    self.owner = owner
    self.startedAt = startedAt
    endedAt = Date()
    switch error {
    case is CancellationError: code = "cancelled"
    case ServerServiceError.unsupported: code = "unsupported"
    case ServerServiceError.versionMismatch(let mismatch): code = mismatch.rawValue
    case ServerServiceError.invalidResponse: code = "invalid_response"
    case ServerServiceError.staleIdentity, is RejectedOwnerEpoch: code = "stale_identity"
    case ServerServiceError.requestMismatch: code = "request_mismatch"
    case ServerServiceError.tooLarge: code = "too_large"
    case ServerServiceError.timeout: code = "timeout"
    case ServerServiceError.disconnected: code = "disconnected"
    case ServerServiceError.transport: code = "transport_failed"
    case ServerServiceError.remote(let remoteCode, _),
      ServerServiceError.remoteWithPhase(let remoteCode, _, _):
      code = Self.remoteCodes.contains(remoteCode) ? remoteCode : "owner_rejected"
    case is DecodingError: code = "invalid_response"
    case is EncodingError: code = "invalid_request"
    default: code = "transport_failed"
    }
  }

  private static let remoteCodes: Set<String> = [
    "unavailable", "incompatible", "invalid_request", "stale_identity", "stale_cursor",
    "unsupported_method", "cancelled", "timeout", "too_large", "busy",
    "storage_bootstrap_required", "storage_schema_too_old", "storage_schema_too_new",
    "storage_invalid_ledger", "storage_filename_conflict", "storage_unavailable",
    "local_owner_required", "missing_connection", "lease_lost",
    "invalid_repository", "operation_exists", "source_changed",
    "profile_missing", "host_key", "key_login_required", "ssh_failed", "ssh_config_forward_failed",
    "server_not_running",
    "version_mismatch", "identity_mismatch", "duplicate_server", "connection_lost",
    "registry_unavailable", "tab_not_found", "id_conflict",
    "stale_generation", "stale_session", "helper_unavailable",
    ServerWireVersionMismatch.viewerLower.rawValue, ServerWireVersionMismatch.remoteLower.rawValue,
  ]

  private static let methods: Set<String> = {
    var result: Set<String> = [
      "server.info", "storage.status", "changes.wait", "ports.scan", "git.watch",
    ]
    for (prefix, suffixes) in [
      ("servers", ["list", "add", "retry", "remove"]),
      ("files", ["list", "stat", "read", "search", "page", "watch"]),
      ("git.command", ["start", "status", "input", "page", "cancel", "ack"]),
      ("git.lease", ["acquire", "renew", "release"]),
      ("ssh.connections", ["read", "operation"]),
      ("ssh.exchange", ["begin", "append", "submit", "status", "page", "release"]),
      ("ssh.tools", ["read", "claim", "reply", "action"]),
      ("ssh.files", ["request"]),
      ("ssh.upload", ["status", "append", "commit", "cancel", "release"]),
      ("ssh.git.command", ["start", "status", "input", "page", "cancel", "ack"]),
      ("ssh.git.lease", ["acquire", "renew", "release"]),
      ("ssh.git", ["capabilities"]),
      ("snippets.exchange", ["begin", "append", "submit", "status", "page", "release"]),
      ("activity", ["history", "get", "health"]),
      ("tools", ["read", "action"]),
      ("tools.open", ["claim", "reply"]),
      ("composer", ["list", "add", "remove", "update"]),
    ] {
      for suffix in suffixes { result.insert("\(prefix).\(suffix)") }
    }
    return result
  }()
}

/// One process-wide destination keeps all service clients on the GUI's existing writer.
public final class ServerServiceDiagnostics: @unchecked Sendable {
  public static let shared = ServerServiceDiagnostics()
  private let lock = NSLock()
  private var recorder: (@Sendable (ServerServiceFailure) -> Void)?

  public func bind(_ recorder: @escaping @Sendable (ServerServiceFailure) -> Void) {
    lock.lock()
    self.recorder = recorder
    lock.unlock()
  }

  public func record(_ failure: ServerServiceFailure) {
    if failure.method == "changes.wait", failure.code == "cancelled" { return }
    lock.lock()
    let destination = recorder
    lock.unlock()
    destination?(failure)
  }
}
