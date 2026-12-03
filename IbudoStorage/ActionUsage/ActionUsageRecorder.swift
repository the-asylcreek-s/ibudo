import Foundation
import IbudoCore
import os

/// Counts action dispatches in memory and writes them in batches. `record` is a lock plus a
/// dictionary increment, so it is safe on the dispatch path; the database is only touched by `flush`.
public final class ActionUsageRecorder: @unchecked Sendable {
  private struct Key: Hashable {
    let day: String
    let actionID: ActionID
    let source: String
    let outcome: ActionUsageOutcome
  }

  private let store: ActionUsageStore
  private let calendar: Calendar
  private let now: @Sendable () -> Date
  private let pending = OSAllocatedUnfairLock<[Key: Int]>(initialState: [:])
  private let timer: DispatchSourceTimer?

  /// Pass a `flushInterval` to flush on a background queue; nil leaves flushing to the caller.
  public init(
    store: ActionUsageStore,
    flushInterval: TimeInterval? = nil,
    calendar: Calendar = .current,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.store = store
    self.calendar = calendar
    self.now = now
    if let flushInterval {
      let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
      timer.schedule(deadline: .now() + flushInterval, repeating: flushInterval)
      self.timer = timer
      timer.setEventHandler { [weak self] in self?.flush() }
      timer.resume()
    } else {
      timer = nil
    }
  }

  deinit { timer?.cancel() }

  public func record(_ actionID: ActionID, source: String, outcome: ActionUsageOutcome) {
    let key = Key(
      day: ActionUsageRow.day(of: now(), in: calendar), actionID: actionID, source: source,
      outcome: outcome)
    pending.withLock { $0[key, default: 0] += 1 }
  }

  /// Writes the pending counts. On failure they are put back so the next flush retries.
  public func flush() {
    let batch = pending.withLock { counts -> [Key: Int] in
      defer { counts = [:] }
      return counts
    }
    guard !batch.isEmpty else { return }
    let rows = batch.map {
      ActionUsageRow(
        day: $0.key.day, actionID: $0.key.actionID, source: $0.key.source,
        outcome: $0.key.outcome, count: $0.value)
    }
    do {
      try store.add(rows)
    } catch {
      pending.withLock { counts in
        for (key, count) in batch { counts[key, default: 0] += count }
      }
    }
  }
}
