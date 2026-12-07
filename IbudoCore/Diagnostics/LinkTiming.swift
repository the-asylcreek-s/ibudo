import Foundation
import os

/// Timing of one ⌘-clicked terminal link, logged the same way on the owner and on a viewer.
/// One `.notice` line per step in the `timing` category:
/// `ibudo.timing click=<id> side=<owner|viewer> step=<name> t=<ms since click> dur=<ms> …`.
public enum LinkTiming {
  public enum Side: String, Sendable { case owner, viewer }

  public struct Click: Sendable {
    public let id: String
    public let side: Side
    public let start: ContinuousClock.Instant
  }

  @TaskLocal public static var click: Click?

  private struct Recent {
    var click: Click
    var path: String?
    var ready = false
    var appeared = false
    var body = false

    func isSet(_ flag: Flag) -> Bool {
      switch flag {
      case .ready: ready
      case .appeared: appeared
      case .body: body
      }
    }
    mutating func set(_ flag: Flag) {
      switch flag {
      case .ready: ready = true
      case .appeared: appeared = true
      case .body: body = true
      }
    }
  }

  private enum Flag { case ready, appeared, body }

  private static let logger = Logger(subsystem: "com.ibudo.app", category: "timing")
  private static let recent = OSAllocatedUnfairLock<Recent?>(initialState: nil)
  /// Work started from a click but outside its task (a running reconcile, a view) is attributed
  /// to the latest click while it is this fresh. Clicks are human-paced, so this rarely clashes.
  private static let attributionWindow: Duration = .seconds(30)

  public static func begin(side: Side) -> Click {
    let click = Click(id: String(UUID().uuidString.prefix(8).lowercased()), side: side, start: .now)
    recent.withLock { $0 = Recent(click: click) }
    return click
  }

  /// The preview pane, load and render events find their click by the path it opens. The path is
  /// only known after the server's reply, while the preview may already be loading: a click with no
  /// path yet binds to the first preview event, and `setPath` does not move a bound path.
  public static func setPath(_ path: String, for click: Click) {
    recent.withLock { if $0?.click.id == click.id, $0?.path == nil { $0?.path = path } }
  }

  /// Ends a click that opened nothing.
  public static func forget(_ click: Click) {
    recent.withLock { if $0?.click.id == click.id { $0 = nil } }
  }

  static func boundPath(for click: Click) -> String? {
    recent.withLock { $0?.click.id == click.id ? $0?.path : nil }
  }

  /// A step of the current click: the task's own, else the latest fresh one.
  public static func log(
    _ step: String, since start: ContinuousClock.Instant? = nil, _ extra: String = ""
  ) {
    guard let click = click ?? latest(path: nil) else { return }
    emit(click, step, since: start, extra)
  }

  /// The preview pane's first SwiftUI body evaluation.
  public static func paneBody(path: String?) {
    guard let path, let click = take(path: path, .body) else { return }
    emit(click, "pane_body", since: nil, "")
  }

  public static func paneAppeared(path: String?) {
    guard let path, let click = take(path: path, .appeared) else { return }
    emit(click, "pane_appeared", since: nil, "")
  }

  /// Returns the load's start when it belongs to a click that has no content yet.
  public static func previewLoadStarted(path: String?) -> ContinuousClock.Instant? {
    guard let path, let click = latest(path: path, pending: .ready) else { return nil }
    emit(click, "preview_load_start", since: nil, "")
    return .now
  }

  public static func previewLoaded(path: String?, since start: ContinuousClock.Instant, state: String) {
    guard let path, let click = take(path: path, .ready) else { return }
    emit(click, "preview_ready", since: start, "state=\(state.prefix { $0 != "(" })")
  }

  static func line(click: Click, step: String, t: Duration, dur: Duration?, extra: String) -> String {
    var line =
      "ibudo.timing click=\(click.id) side=\(click.side.rawValue) step=\(step) t=\(ms(t)) dur=\(ms(dur ?? .zero))"
    if !extra.isEmpty { line += " \(extra)" }
    return line
  }

  static func ms(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
  }

  private static func emit(
    _ click: Click, _ step: String, since start: ContinuousClock.Instant?, _ extra: String
  ) {
    let now = ContinuousClock.now
    let text = line(click: click, step: step, t: now - click.start, dur: start.map { now - $0 }, extra: extra)
    logger.notice("\(text, privacy: .public)")
  }

  /// The fresh click that opens `path`, or has no path yet (it then binds to `path`).
  private static func latest(path: String?, pending: Flag? = nil) -> Click? {
    recent.withLock { state in
      guard var current = state, ContinuousClock.now - current.click.start < attributionWindow
      else { return nil }
      if let path, current.path != nil, current.path != path { return nil }
      if let pending, current.isSet(pending) { return nil }
      if let path {
        current.path = path
        state = current
      }
      return current.click
    }
  }

  /// Marks the event as seen for the click that opens `path`; nil when already seen or unmatched.
  private static func take(path: String, _ flag: Flag) -> Click? {
    recent.withLock { state in
      guard var current = state, ContinuousClock.now - current.click.start < attributionWindow,
        current.path == nil || current.path == path, !current.isSet(flag)
      else { return nil }
      current.path = path
      current.set(flag)
      state = current
      return current.click
    }
  }
}
