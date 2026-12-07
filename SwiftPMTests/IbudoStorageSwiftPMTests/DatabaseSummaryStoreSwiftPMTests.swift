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
    #expect(summary.tableCount == 15)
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
    let activityEventStore = ActivityEventStore(database: result.database)
    _ = try activityEventStore.append(
      ActivityEventDraft(
        id: "event-1",
        category: .system,
        eventType: "system.test",
        severity: .info,
        status: .succeeded,
        summary: "Test"
      )
    )

    let summary = try await DatabaseSummaryStore(database: result.database)
      .diagnostics(recoveryState: .opened)

    #expect(summary.rowCounts["activity_events"] == 1)
    #expect(summary.schemaVersion == 3)
  }
}
