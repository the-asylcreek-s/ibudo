import Darwin
import Foundation
import os

/// Permanent latency instruments, read by `scripts/measure-ibudo.py`. One `.debug` line per sample
/// in the `timing` category: `rpc method=… transport=… ms=… ok=…`, `echo transport=… ms=…`,
/// `launch step=… ms=…`. `transport` is `local` or `forwarded`.
public enum PerfTiming {
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "timing")
  private static let firstSnapshotLogged = OSAllocatedUnfairLock(initialState: false)

  public static func logRPC(method: String, transport: String, elapsed: Duration, ok: Bool) {
    let ms = milliseconds(elapsed)
    logger.debug(
      "rpc method=\(method, privacy: .public) transport=\(transport, privacy: .public) ms=\(ms, format: .fixed(precision: 1), privacy: .public) ok=\(ok, privacy: .public)"
    )
  }

  public static func logEcho(transport: String, elapsed: Duration) {
    let ms = milliseconds(elapsed)
    logger.debug(
      "echo transport=\(transport, privacy: .public) ms=\(ms, format: .fixed(precision: 1), privacy: .public)"
    )
  }

  public static func logLaunch(step: String) {
    guard let ms = millisecondsSinceProcessStart() else { return }
    logger.debug(
      "launch step=\(step, privacy: .public) ms=\(ms, format: .fixed(precision: 0), privacy: .public)"
    )
  }

  /// The first terminal snapshot of this process; later ones are not launch cost.
  public static func logFirstSnapshotOnce() {
    let first = firstSnapshotLogged.withLock { logged -> Bool in
      defer { logged = true }
      return !logged
    }
    if first { logLaunch(step: "first_snapshot") }
  }

  private static func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
  }

  private static func millisecondsSinceProcessStart() -> Double? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    let startSeconds = Double(start.tv_sec) + Double(start.tv_usec) / 1e6
    return (Date().timeIntervalSince1970 - startSeconds) * 1_000
  }
}

/// Time from the first keystroke still waiting for output to that output. Pure, so callers
/// inject instants.
public struct EchoTimer: Sendable {
  /// A longer gap is idle time, not an echo.
  static let limit: Duration = .seconds(2)

  private var start: ContinuousClock.Instant?

  public init() {}

  public mutating func input(_ now: ContinuousClock.Instant) {
    if start == nil { start = now }
  }

  public mutating func output(_ now: ContinuousClock.Instant) -> Duration? {
    defer { start = nil }
    guard let start else { return nil }
    let elapsed = now - start
    return elapsed > Self.limit ? nil : elapsed
  }
}
