import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("DatabaseSummaryStore")
struct DatabaseSummaryStoreSwiftPMTests {
  @Test
  func launchSummaryReportsSchemaVersionMigrationsAndKnownTableCount() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema, .commandUsageSchema])
    )
    let result = try bootstrapper.bootstrap()
    try result.database.queue.write { db in
      try db.execute(sql: "CREATE TABLE unrelated_table (id INTEGER)")
    }

    let summary = try DatabaseSummaryStore(database: result.database).launchSummary()

    #expect(summary.schemaVersion == 2)
    #expect(summary.appliedMigrationVersions == [1, 2])
    #expect(summary.pendingMigrationVersions == [])
  }

  @Test
  func diagnosticsReportsActivityEventsAfterMigration() async throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(
        migrations: [.initialSchema, .commandUsageSchema, .activityEventsSchema]
      )
    )
    let result = try bootstrapper.bootstrap()
    try await result.database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO activity_events (
            id, occurred_at, category, event_type, severity, status, summary, attention_state,
            metadata
          ) VALUES ('event-1', '2026-06-05T10:00:00.000Z', 'system', 'system.test', 'info',
            'succeeded', 'Test', 'none', '{}')
          """)
    }

    let summary = try await DatabaseSummaryStore(database: result.database)
      .diagnostics(recoveryState: .opened)

    #expect(summary.rowCounts["activity_events"] == 1)
    #expect(summary.schemaVersion == 3)
  }
}
