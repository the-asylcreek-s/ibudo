import Foundation
import os

/// Millisecond ISO 8601 timestamps from shared formatters: building an `ISO8601DateFormatter`
/// costs ~0.2 ms, and session writes, activity appends and trace spans format on the main thread.
public enum ISO8601Timestamp {
  private static let fractional = lockedFormatter([.withInternetDateTime, .withFractionalSeconds])
  private static let wholeSecond = lockedFormatter([.withInternetDateTime])

  public static func string(from date: Date) -> String {
    fractional.withLockUnchecked { $0.string(from: date) }
  }

  /// Accepts timestamps with or without fractional seconds.
  public static func date(from text: String) -> Date? {
    fractional.withLockUnchecked { $0.date(from: text) }
      ?? wholeSecond.withLockUnchecked { $0.date(from: text) }
  }

  private static func lockedFormatter(
    _ options: ISO8601DateFormatter.Options
  ) -> OSAllocatedUnfairLock<ISO8601DateFormatter> {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = options
    return OSAllocatedUnfairLock(uncheckedState: formatter)
  }
}
