import Foundation

/// A foreground color range in the UTF-16 coordinates of an immutable source snapshot.
public struct NativeSyntaxToken: Sendable, Equatable, Codable {
  public let offset: Int
  public let length: Int
  public let color: String

  public init(offset: Int, length: Int, color: String) {
    self.offset = offset
    self.length = length
    self.color = color
  }
}

/// Opt-in limit a caller installs around one highlight call: only the first `current` lines need colors,
/// so the highlighter stops tokenizing after them. Tokens for those lines are identical to a full highlight.
public enum NativeSyntaxLineLimit {
  @TaskLocal public static var current: Int?
}

/// Where one highlight call spent its time, for diagnostics only.
public struct NativeSyntaxTiming: Sendable, Equatable {
  /// Waiting behind other highlight calls on the highlighter's serial queue.
  public let queueMilliseconds: Double
  /// JavaScriptCore work and token bridging, including lazy grammar compilation.
  public let engineMilliseconds: Double
  /// The language's grammar was loaded by this call, so its scanners compiled from scratch.
  public let coldLanguage: Bool
  /// Served from recent results without running the engine.
  public let cached: Bool

  public init(queueMilliseconds: Double, engineMilliseconds: Double, coldLanguage: Bool, cached: Bool = false) {
    self.queueMilliseconds = queueMilliseconds
    self.engineMilliseconds = engineMilliseconds
    self.coldLanguage = coldLanguage
    self.cached = cached
  }
}

/// Opt-in collector a caller installs around one highlight call; the highlighter reports into it when present.
public final class NativeSyntaxTimingRecorder: @unchecked Sendable {
  @TaskLocal public static var current: NativeSyntaxTimingRecorder?

  private let lock = NSLock()
  private var recorded: NativeSyntaxTiming?

  public init() {}

  public var timing: NativeSyntaxTiming? { lock.withLock { recorded } }

  public func record(_ timing: NativeSyntaxTiming) {
    lock.withLock { recorded = timing }
  }
}
