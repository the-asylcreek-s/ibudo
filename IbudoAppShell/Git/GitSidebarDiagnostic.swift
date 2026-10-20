import Foundation
import IbudoCore

/// Metadata only: source text, comment text, and underlying error descriptions never enter diagnostics.
public struct GitSidebarDiagnostic: Sendable {
  public enum Operation: String, Sendable {
    case contextReset = "context_reset"
    case statistics, load, cacheEviction = "cache_eviction", syntax, contextExpansion = "context_expansion"
    case commentContext = "comment_context", commentAdd = "comment_add", commentUpdate = "comment_update", commentRemove = "comment_remove"
  }
  public enum Outcome: String, Sendable { case succeeded, failed, cancelled, stale, reused, fallback }

  public let operation: Operation
  public let mode: DiffLaneIdentity
  public let path: String?
  public let requestID = UUID().uuidString
  public let startedAt = Date()
  private let started = ContinuousClock.now
  public var cacheHit = false
  public var retainedStaleData = false
  public var count: Int?
  public var outcome: Outcome = .cancelled
  public var needsAttention = false
  public var reason: String?
  public var durationMilliseconds: Double {
    let duration = started.duration(to: .now).components
    return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
  }

  public init(_ operation: Operation, mode: DiffLaneIdentity, path: String? = nil) {
    self.operation = operation
    self.mode = mode
    self.path = path
  }
}
