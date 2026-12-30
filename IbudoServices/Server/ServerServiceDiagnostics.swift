import Foundation
import IbudoCore

public struct ServerServiceFailure: Sendable {
  public let method: String
  public let requestID: String
  public let code: String
  public let owner: ServerIdentity?
  public let startedAt: Date
  public let endedAt: Date
  /// Identical failures withheld since the previous one reported for the same owner, method and code.
  public internal(set) var suppressedCount = 0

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
    "profile_missing", "host_key", "key_login_required", "ssh_failed",
    "server_not_running",
    "version_mismatch", "identity_mismatch", "duplicate_server", "connection_lost",
    "registry_unavailable", "tab_not_found", "id_conflict",
    "network_off", "network_unavailable", "port_in_use", "listen_failed",
    "network_unreachable", "wrong_code", "code_expired", "not_paired", "public_address",
    "saved_over_ssh", "name_too_long", "network_refused", "network_silent", "name_not_found",
    "not_ibudo",
    "stale_generation", "stale_session", "helper_unavailable",
    ServerWireVersionMismatch.viewerLower.rawValue, ServerWireVersionMismatch.remoteLower.rawValue,
  ]

  private static let methods: Set<String> = {
    var result: Set<String> = [
      "server.info", "storage.status", "changes.wait", "ports.scan", "git.watch",
    ]
    for (prefix, suffixes) in [
      ("servers", ["list", "add", "retry", "remove", "kick"]),
      ("network", ["read", "setEnabled", "startPairing", "cancelPairing", "removeDevice"]),
      ("files", ["list", "stat", "read", "search", "page", "watch"]),
      ("git.command", ["start", "status", "input", "page", "cancel", "ack"]),
      ("git.lease", ["acquire", "renew", "release"]),
      ("ssh.connections", ["read", "operation"]),
      ("ssh.exchange", ["begin", "append", "submit", "status", "page", "release"]),
      ("ssh.tools", ["read", "claim", "reply", "action"]),
      ("ssh.files", ["request", "watch"]),
      ("ssh.files.index", ["open", "page", "refresh", "changes"]),
      ("ssh.ports", ["scan"]),
      ("ssh.upload", ["status", "append", "commit", "cancel", "release"]),
      ("ssh.git.command", ["start", "status", "input", "page", "cancel", "ack"]),
      ("ssh.git.lease", ["acquire", "renew", "release"]),
      ("ssh.git", ["capabilities", "watch"]),
      ("snippets.exchange", ["begin", "append", "submit", "status", "page", "release"]),
      ("activity", ["history", "get", "health"]),
      ("tools", ["read", "action"]),
      ("composer", ["list", "add", "remove", "update"]),
    ] {
      for suffix in suffixes { result.insert("\(prefix).\(suffix)") }
    }
    return result
  }()
}

/// One process-wide destination keeps all service clients on the GUI's existing writer.
///
/// A retry loop against an unreachable server fails the same way every attempt. The first failure
/// of an (owner, method, code) goes out at once; repeats inside `repeatInterval` are counted, and
/// the next one after it goes out carrying the count. Failures that differ are never merged.
public final class ServerServiceDiagnostics: @unchecked Sendable {
  public static let shared = ServerServiceDiagnostics()
  private struct Key: Hashable {
    let owner: String?
    let method: String
    let code: String
  }

  private let lock = NSLock()
  private let repeatInterval: TimeInterval
  private let now: @Sendable () -> Date
  private var recorder: (@Sendable (ServerServiceFailure) -> Void)?
  private var reported: [Key: (at: Date, suppressed: Int)] = [:]

  public init(repeatInterval: TimeInterval = 60, now: @escaping @Sendable () -> Date = { Date() }) {
    self.repeatInterval = repeatInterval
    self.now = now
  }

  public func bind(_ recorder: @escaping @Sendable (ServerServiceFailure) -> Void) {
    lock.lock()
    self.recorder = recorder
    lock.unlock()
  }

  public func record(_ failure: ServerServiceFailure) {
    if failure.method == "changes.wait", failure.code == "cancelled" { return }
    var failure = failure
    let key = Key(owner: failure.owner?.serverID, method: failure.method, code: failure.code)
    lock.lock()
    let current = now()
    if let previous = reported[key], current.timeIntervalSince(previous.at) < repeatInterval {
      reported[key]?.suppressed += 1
      lock.unlock()
      return
    }
    failure.suppressedCount = reported[key]?.suppressed ?? 0
    reported[key] = (current, 0)
    let destination = recorder
    lock.unlock()
    destination?(failure)
  }
}
