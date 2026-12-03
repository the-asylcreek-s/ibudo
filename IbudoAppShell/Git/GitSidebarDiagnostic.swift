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
  /// One revision's highlight call within a syntax request.
  public struct SyntaxSide: Sendable {
    public let name: String
    public let lines: Int
    public let totalMilliseconds: Double
    public let timing: NativeSyntaxTiming?
  }

  public let operation: Operation
  /// The lane of the file the operation read, when it read one lane.
  public let lane: DiffLaneIdentity?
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
  /// Syntax only: time spent fetching the full-context diff that supplies source text.
  public var fetchMilliseconds: Double?
  public var syntaxSides: [SyntaxSide] = []
  public var durationMilliseconds: Double { Self.milliseconds(since: started) }

  static func milliseconds(since start: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: .now).components
    return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
  }

  public init(_ operation: Operation, lane: DiffLaneIdentity? = nil, path: String? = nil) {
    self.operation = operation
    self.lane = lane
    self.path = path
  }
}
