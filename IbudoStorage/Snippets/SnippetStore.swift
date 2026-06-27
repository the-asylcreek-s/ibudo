import Foundation
import GRDB
import IbudoCore

public struct SnippetStore: Sendable {
  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func create(id: SnippetID, draft: SnippetDraft, at timestamp: Date) throws -> Snippet {
    let normalizedDraft = try draft.normalized()
    let storedTimestamp = try Self.storedTimestamp(from: timestamp)

    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO snippets (id, title, body, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?)
          """,
        arguments: [
          id.rawValue,
          normalizedDraft.title,
          normalizedDraft.body,
          storedTimestamp.rawValue,
          storedTimestamp.rawValue,
        ]
      )
    }

    return try Snippet(
      id: id,
      title: normalizedDraft.title,
      body: normalizedDraft.body,
      createdAt: storedTimestamp.date,
      updatedAt: storedTimestamp.date
    )
  }

  public func snippet(id: SnippetID) throws -> Snippet? {
    try database.queue.read { db in
      guard
        let row = try Row.fetchOne(
          db,
          sql: """
            SELECT id, title, body, created_at, updated_at
            FROM snippets
            WHERE id = ?
            """,
          arguments: [id.rawValue]
        )
      else {
        return nil
      }
      return try Self.snippet(from: row)
    }
  }

  public func listSnippets() throws -> [Snippet] {
    try database.queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT id, title, body, created_at, updated_at
          FROM snippets
          ORDER BY julianday(updated_at) DESC, title COLLATE NOCASE ASC, id ASC
          """
      ).map(Self.snippet(from:))
    }
  }

  public func update(id: SnippetID, draft: SnippetDraft, at timestamp: Date) throws -> Snippet? {
    let normalizedDraft = try draft.normalized()
    let storedTimestamp = try Self.storedTimestamp(from: timestamp)

    return try database.queue.write { db in
      guard
        let existingRow = try Row.fetchOne(
          db,
          sql: """
            SELECT id, title, body, created_at, updated_at
            FROM snippets
            WHERE id = ?
            """,
          arguments: [id.rawValue]
        )
      else {
        return nil
      }

      let createdAt = try Self.parseTimestamp(
        existingRow["created_at"],
        columnName: "created_at"
      )

      try db.execute(
        sql: """
          UPDATE snippets
          SET title = ?, body = ?, updated_at = ?
          WHERE id = ?
          """,
        arguments: [
          normalizedDraft.title,
          normalizedDraft.body,
          storedTimestamp.rawValue,
          id.rawValue,
        ]
      )

      return try Snippet(
        id: id,
        title: normalizedDraft.title,
        body: normalizedDraft.body,
        createdAt: createdAt,
        updatedAt: storedTimestamp.date
      )
    }
  }

  public func delete(id: SnippetID) throws -> Bool {
    try database.queue.write { db in
      try db.execute(
        sql: "DELETE FROM snippets WHERE id = ?",
        arguments: [id.rawValue]
      )
      return (try Int.fetchOne(db, sql: "SELECT changes()") ?? 0) > 0
    }
  }

  private static func snippet(from row: Row) throws -> Snippet {
    try Snippet(
      id: SnippetID(row["id"]),
      title: row["title"],
      body: row["body"],
      createdAt: parseTimestamp(row["created_at"], columnName: "created_at"),
      updatedAt: parseTimestamp(row["updated_at"], columnName: "updated_at")
    )
  }

  private static func parseTimestamp(_ value: String, columnName: String) throws -> Date {
    if let date = timestampFormatterWithFractional().date(from: value)
      ?? timestampFormatterWithoutFractional().date(from: value)
    {
      return date
    }

    throw DatabaseError(
      resultCode: .SQLITE_MISMATCH,
      message: "Invalid snippets.\(columnName) timestamp"
    )
  }

  private static func storedTimestamp(from date: Date) throws -> (rawValue: String, date: Date) {
    let rawValue = timestampFormatterWithFractional().string(from: date)
    let parsedDate = try parseTimestamp(rawValue, columnName: "timestamp")
    return (rawValue, parsedDate)
  }

  private static func timestampFormatterWithFractional() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  private static func timestampFormatterWithoutFractional() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }
}
