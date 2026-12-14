import Foundation
import GRDB
import Testing

@testable import IbudoStorage

@Suite("ActivityEventMigration")
struct ActivityEventMigrationSwiftPMTests {
  @Test
  func migrationCreatesActivityEventColumnsAndIndexes() throws {
    let database = try StorageTestFixture.migratedDatabase()

    let columns = try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(activity_events)")
        .compactMap { row in row["name"] as String? }
    }

    #expect(columns.contains("occurred_at"))
    #expect(columns.contains("category"))
    #expect(columns.contains("event_type"))
    #expect(columns.contains("status"))
    #expect(columns.contains("attention_state"))
    #expect(columns.contains("repo_path"))
    #expect(columns.contains("trace_id"))

    let indexes = try database.queue.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT name FROM sqlite_master
          WHERE type = 'index' AND tbl_name = 'activity_events'
          ORDER BY name
          """
      )
    }

    #expect(indexes.contains("idx_activity_events_occurred_at"))
    #expect(indexes.contains("idx_activity_events_category_occurred_at"))
    #expect(indexes.contains("idx_activity_events_action_occurred_at"))
    #expect(indexes.contains("idx_activity_events_pane_occurred_at"))
    #expect(indexes.contains("idx_activity_events_repo_occurred_at"))
    #expect(!indexes.contains("idx_activity_events_created"))

    let legacyTableExists = try database.queue.read { db in
      try Int.fetchOne(
        db,
        sql: """
          SELECT EXISTS(
            SELECT 1
            FROM sqlite_master
            WHERE type = 'table' AND name = 'activity_events_legacy'
          )
          """
      ) == 1
    }
    #expect(!legacyTableExists)
  }

  @Test
  func activityEventsMigrationRunsOnlyOnce() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())

    _ = try MigrationRunner(migrations: [.initialSchema, .commandUsageSchema]).migrate(database)
    let firstResult = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)
    let secondResult = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)

    #expect(firstResult.schemaVersion == 3)
    #expect(firstResult.appliedMigrations.map(\.version) == [3])
    #expect(secondResult.schemaVersion == 3)
    #expect(secondResult.appliedMigrations == [])
    #expect(secondResult.pendingMigrations == [])
  }

  @Test
  func migrationPreservesLegacyRows() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: [.initialSchema, .commandUsageSchema]).migrate(database)

    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO activity_events (id, domain, severity, message, payload, created_at)
          VALUES ('legacy-1', 'config', 'warning', 'Invalid config', '{"source":"config.toml"}', '2027-01-15T08:00:00.000Z')
          """
      )
    }

    _ = try MigrationRunner(migrations: [
      .initialSchema, .commandUsageSchema, .activityEventsSchema,
    ])
    .migrate(database)

    let row = try database.queue.read { db in
      try Row.fetchOne(db, sql: "SELECT * FROM activity_events WHERE id = 'legacy-1'")
    }

    #expect(row?["occurred_at"] as String? == "2027-01-15T08:00:00.000Z")
    #expect(row?["category"] as String? == "config")
    #expect(row?["severity"] as String? == "warning")
    #expect(row?["status"] as String? == "failed")
    #expect(row?["event_type"] as String? == "legacy.activity_event")
    #expect(row?["summary"] as String? == "Invalid config")
    #expect(row?["diagnostic_code"] as String? == "legacy_metadata_replaced")
    #expect(row?["metadata"] as String? == "{}")
  }

  @Test
  func migrationAcceptsNonFractionalLegacyTimestamp() throws {
    let database = try migratedDatabaseWithoutActivityEvents()
    try insertLegacyActivityEvent(
      into: database,
      id: "legacy-ts",
      payload: "{\"source\":\"migration\"}",
      createdAt: "2026-06-05T10:00:00Z"
    )
    _ = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)

    let events = try database.queue.read { db in
      try Row.fetchAll(db, sql: "SELECT id, summary FROM activity_events ORDER BY id")
    }

    #expect(events.map { $0["id"] as String } == ["legacy-ts"])
    #expect(events.first?["summary"] as String? == "Invalid config")
  }

  @Test
  func legacyPayloadsThatAreNotObjectsAreNormalizedToEmptyMetadata() throws {
    let database = try migratedDatabaseWithoutActivityEvents()
    let payloads: [String] = [
      "",
      "123",
      "[\"one\", \"two\"]",
      "not-json",
    ]

    for (index, payload) in payloads.enumerated() {
      try insertLegacyActivityEvent(
        into: database,
        id: "legacy-payload-\(index)",
        severity: "debug",
        message: "payload \(index)",
        payload: payload,
        createdAt: "2026-06-05T10:00:0\(index)Z"
      )
    }

    _ = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)

    let metadata = try database.queue.read { db in
      try String.fetchAll(db, sql: "SELECT metadata FROM activity_events")
    }

    #expect(metadata == Array(repeating: "{}", count: 4))
  }

  @Test
  func legacyPayloadMetadataIsReplacedBeforePersistence() throws {
    let database = try migratedDatabaseWithoutActivityEvents()
    try insertLegacyActivityEvent(
      into: database,
      id: "legacy-secret",
      payload: #"{"token":"secret-token","stderr":"Authorization: Bearer abc123"}"#,
      createdAt: "2026-06-05T10:00:00Z"
    )

    _ = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)

    let row = try database.queue.read { db in
      try Row.fetchOne(
        db, sql: "SELECT metadata, diagnostic_code FROM activity_events WHERE id = 'legacy-secret'")
    }

    #expect(row?["metadata"] as String? == "{}")
    #expect(row?["diagnostic_code"] as String? == "legacy_metadata_replaced")
  }

  private func migratedDatabaseWithoutActivityEvents() throws -> AppDatabase {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: [.initialSchema, .commandUsageSchema]).migrate(database)
    return database
  }

  private func insertLegacyActivityEvent(
    into database: AppDatabase,
    id: String,
    severity: String = "warning",
    message: String = "Invalid config",
    payload: String,
    createdAt: String
  ) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO activity_events (id, domain, severity, message, payload, created_at)
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [id, "config", severity, message, payload, createdAt]
      )
    }
  }
}
