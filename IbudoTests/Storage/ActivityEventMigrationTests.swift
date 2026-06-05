import GRDB
import XCTest

@testable import IbudoStorage

final class ActivityEventMigrationTests: XCTestCase {
  func testMigrationCreatesActivityEventColumnsAndIndexes() throws {
    let database = try Self.migratedDatabase()

    let columns = try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(activity_events)")
        .compactMap { row in row["name"] as String? }
    }

    XCTAssertTrue(columns.contains("occurred_at"))
    XCTAssertTrue(columns.contains("category"))
    XCTAssertTrue(columns.contains("event_type"))
    XCTAssertTrue(columns.contains("status"))
    XCTAssertTrue(columns.contains("attention_state"))
    XCTAssertTrue(columns.contains("repo_path"))
    XCTAssertTrue(columns.contains("trace_id"))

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

    XCTAssertTrue(indexes.contains("idx_activity_events_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_category_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_action_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_pane_occurred_at"))
    XCTAssertTrue(indexes.contains("idx_activity_events_repo_occurred_at"))
    XCTAssertFalse(indexes.contains("idx_activity_events_created"))

    let legacyTableExists = try database.queue.read { db in
      let hasLegacyIndex =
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
      return hasLegacyIndex
    }
    XCTAssertFalse(legacyTableExists)
  }

  func testActivityEventsMigrationRunsOnlyOnce() throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)

    _ = try MigrationRunner(migrations: [.initialSchema, .commandUsageSchema]).migrate(database)
    let firstResult = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)
    let secondResult = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)

    XCTAssertEqual(firstResult.schemaVersion, 3)
    XCTAssertEqual(firstResult.appliedMigrations.map(\.version), [3])
    XCTAssertEqual(secondResult.schemaVersion, 3)
    XCTAssertEqual(secondResult.appliedMigrations, [])
    XCTAssertEqual(secondResult.pendingMigrations, [])
  }

  func testMigrationPreservesLegacyRows() throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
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

    XCTAssertEqual(row?["occurred_at"] as String?, "2027-01-15T08:00:00.000Z")
    XCTAssertEqual(row?["category"] as String?, "config")
    XCTAssertEqual(row?["severity"] as String?, "warning")
    XCTAssertEqual(row?["status"] as String?, "failed")
    XCTAssertEqual(row?["event_type"] as String?, "legacy.activity_event")
    XCTAssertEqual(row?["summary"] as String?, "Invalid config")
    XCTAssertEqual(row?["diagnostic_code"] as String?, "legacy_metadata_replaced")
    XCTAssertEqual(row?["metadata"] as String?, "{}")
  }

  func testMigrationAcceptsNonFractionalLegacyTimestamp() throws {
    let database = try Self.migratedDatabaseWithoutActivityEvents()
    try insertLegacyActivityEvent(
      into: database,
      id: "legacy-ts",
      payload: "{\"source\":\"migration\"}",
      createdAt: "2026-06-05T10:00:00Z"
    )
    _ = try MigrationRunner(migrations: [.activityEventsSchema]).migrate(database)
    let store = ActivityEventStore(database: database)

    let events = try store.recent(limit: 10)

    XCTAssertEqual(events.map(\.draft.id), ["legacy-ts"])
    XCTAssertEqual(events.first?.draft.summary, "Invalid config")
  }

  func testLegacyPayloadsThatAreNotObjectsAreNormalizedToEmptyMetadata() throws {
    let database = try Self.migratedDatabaseWithoutActivityEvents()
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
    let store = ActivityEventStore(database: database)

    let events = try store.recent(limit: 10)

    XCTAssertEqual(events.count, 4)
    for event in events {
      XCTAssertEqual(event.draft.metadata, [:])
    }
  }

  func testLegacyPayloadMetadataIsReplacedBeforePersistence() throws {
    let database = try Self.migratedDatabaseWithoutActivityEvents()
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

    XCTAssertEqual(row?["metadata"] as String?, "{}")
    XCTAssertEqual(row?["diagnostic_code"] as String?, "legacy_metadata_replaced")
  }

  private static func migratedDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }

  private static func migratedDatabaseWithoutActivityEvents() throws -> AppDatabase {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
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
