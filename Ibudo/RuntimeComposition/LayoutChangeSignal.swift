import Foundation

/// Fires when the workspace store's pane layout changed (a snapshot install or an applied batch).
/// Waiters re-test their condition on each fire instead of polling the store.
@MainActor
final class LayoutChangeSignal {
  private var subscribers: [UUID: AsyncStream<Void>.Continuation] = [:]

  var subscriberCount: Int { subscribers.count }

  func fire() {
    for continuation in subscribers.values { continuation.yield() }
  }

  /// True once `condition` holds, false after `timeout` or when the waiting task is cancelled.
  /// The subscription and the first check share one main-actor turn, so a change cannot slip between.
  func wait(timeout: Duration, until condition: @MainActor () -> Bool) async -> Bool {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    subscribers[id] = continuation
    let deadline = Task {
      try? await Task.sleep(for: timeout)
      continuation.finish()
    }
    defer {
      subscribers[id] = nil
      continuation.finish()
      deadline.cancel()
    }
    if condition() { return true }
    for await _ in stream where condition() { return true }
    return !Task.isCancelled && condition()
  }
}
