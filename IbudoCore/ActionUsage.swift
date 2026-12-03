import Foundation

public enum ActionUsageOutcome: String, CaseIterable, Sendable {
  case succeeded
  case unavailable
  case requiresConfirmation = "requires_confirmation"
  case failed
}

/// One aggregated usage counter. Holds only ids and a count, never payloads or paths.
public struct ActionUsageRow: Equatable, Sendable {
  public let day: String
  public let actionID: ActionID
  public let source: String
  public let outcome: ActionUsageOutcome
  public let count: Int

  public init(
    day: String, actionID: ActionID, source: String, outcome: ActionUsageOutcome, count: Int
  ) {
    self.day = day
    self.actionID = actionID
    self.source = source
    self.outcome = outcome
    self.count = count
  }
}

extension ActionUsageRow {
  /// Local calendar day, `YYYY-MM-DD`. Compares correctly as a string.
  public static func day(of date: Date, in calendar: Calendar) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

public enum UsageRecordingPolicy {
  /// Only the installed production app records. Debug builds and test runs would pollute the numbers.
  public static func isEnabled(namespace: String, underXCTest: Bool) -> Bool {
    !underXCTest && namespace == AppStorageNamespace.defaultValue
  }
}
