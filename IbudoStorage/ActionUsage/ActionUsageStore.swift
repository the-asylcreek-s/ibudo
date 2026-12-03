import Foundation
import GRDB
import IbudoCore

extension DatabaseMigration {
  public static let actionUsageDailySchema = DatabaseMigration(
    version: 2,
    identifier: "002_action_usage_daily",
    statements: [
      """
      CREATE TABLE action_usage_daily (
        day TEXT NOT NULL,
        action_id TEXT NOT NULL,
        source TEXT NOT NULL,
        outcome TEXT NOT NULL,
        count INTEGER NOT NULL,
        PRIMARY KEY (day, action_id, source, outcome)
      ) WITHOUT ROWID
      """
    ]
  )
}

/// Daily action counters in `client.sqlite`. Separate from `command_usage`, which only ranks the palette.
public struct ActionUsageStore: Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func add(_ rows: [ActionUsageRow]) throws {
    guard !rows.isEmpty else { return }
    try database.queue.write { db in
      for row in rows {
        try db.execute(
          sql: """
            INSERT INTO action_usage_daily (day, action_id, source, outcome, count)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(day, action_id, source, outcome) DO UPDATE SET
              count = action_usage_daily.count + excluded.count
            """,
          arguments: [row.day, row.actionID.rawValue, row.source, row.outcome.rawValue, row.count]
        )
      }
    }
  }

  public func allRows() throws -> [ActionUsageRow] {
    try database.queue.read { db in
      try Row.fetchAll(
        db, sql: "SELECT day, action_id, source, outcome, count FROM action_usage_daily"
      ).compactMap { row in
        guard let outcome = ActionUsageOutcome(rawValue: row["outcome"]) else { return nil }
        return ActionUsageRow(
          day: row["day"], actionID: ActionID(row["action_id"]), source: row["source"],
          outcome: outcome, count: row["count"])
      }
    }
  }
}
