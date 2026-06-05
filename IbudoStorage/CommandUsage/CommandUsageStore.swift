import Foundation
import GRDB
import IbudoCore

public struct CommandUsageEntry: Equatable, Sendable {
  public let actionID: ActionID
  public let useCount: Int
  public let lastUsedAt: Date
}

public struct CommandUsageStore: Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func recordUse(actionID: ActionID, at usedAt: Date = Date()) throws {
    let timestamp = Self.timestampFormatter().string(from: usedAt)
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO command_usage (action_id, use_count, last_used_at)
          VALUES (?, 1, ?)
          ON CONFLICT(action_id) DO UPDATE SET
            use_count = command_usage.use_count + 1,
            last_used_at = excluded.last_used_at
          """,
        arguments: [actionID.rawValue, timestamp]
      )
    }
  }

  public func usageEntry(actionID: ActionID) throws -> CommandUsageEntry? {
    try database.queue.read { db in
      guard
        let row = try Row.fetchOne(
          db,
          sql: """
            SELECT action_id, use_count, last_used_at
            FROM command_usage
            WHERE action_id = ?
            """,
          arguments: [actionID.rawValue]
        )
      else {
        return nil
      }
      return try Self.entry(from: row)
    }
  }

  public func usageHistory(limit: Int) throws -> [CommandUsageEntry] {
    guard limit > 0 else {
      return []
    }

    return try database.queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT action_id, use_count, last_used_at
          FROM command_usage
          ORDER BY last_used_at DESC, action_id ASC
          LIMIT ?
          """,
        arguments: [limit]
      ).map(Self.entry(from:))
    }
  }

  public func frecencyScores(now: Date = Date()) throws -> [ActionID: Int] {
    try database.queue.read { db in
      let rows = try Row.fetchCursor(
        db,
        sql: """
          SELECT action_id, use_count, last_used_at
          FROM command_usage
          """
      )
      var scores: [ActionID: Int] = [:]
      while let row = try rows.next() {
        let entry = try Self.entry(from: row)
        let ageHours = max(0, now.timeIntervalSince(entry.lastUsedAt) / 3_600)
        let recency = max(0, 100 - Int(ageHours))
        let frequency = min(entry.useCount, 10) * 10
        scores[entry.actionID] = frequency + recency
      }
      return scores
    }
  }

  private static func timestampFormatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  private static func entry(from row: Row) throws -> CommandUsageEntry {
    let rawTimestamp: String = row["last_used_at"]
    guard
      let lastUsedAt = timestampFormatter().date(from: rawTimestamp)
        ?? legacyDate(from: rawTimestamp)
    else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH,
        message: "Invalid command_usage.last_used_at timestamp"
      )
    }

    return CommandUsageEntry(
      actionID: ActionID(row["action_id"]),
      useCount: row["use_count"],
      lastUsedAt: lastUsedAt
    )
  }

  private static func legacyDate(from rawTimestamp: String) -> Date? {
    guard let seconds = TimeInterval(rawTimestamp) else {
      return nil
    }
    return Date(timeIntervalSince1970: seconds)
  }
}
