import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("DatabaseSummaryStore")
struct DatabaseSummaryStoreSwiftPMTests {
  @Test
  func summaryReportsSchemaVersionMigrationsAndRowCounts() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema, .commandUsageSchema])
    )
    let result = try bootstrapper.bootstrap()

    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened,
      knownTables: DatabaseSummaryStore.defaultKnownTables
    )

    #expect(summary.databaseURL == databaseURL)
    #expect(summary.schemaVersion == 2)
    #expect(summary.appliedMigrationVersions == [1, 2])
    #expect(summary.pendingMigrationVersions == [])
    #expect(summary.rowCounts["schema_migrations"] == 2)
    #expect(summary.rowCounts["session_windows"] == 0)
  }

  @Test
  func summaryReportsActivityEventsAfterMigration() throws {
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

    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    #expect(summary.rowCounts["activity_events"] == 1)
    #expect(summary.schemaVersion == 3)
  }

  @Test
  func summaryReportsFileSearchDerivedRowCounts() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()
    let root = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1"
    )
    let generation = root.indexGeneration
    let store = FileSearchIndexStore(database: result.database)

    try store.upsertRootStatus(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      generation: generation,
      contentRevision: root.contentRevision
    )
    try store.replaceRecords(
      root: root,
      generation: generation,
      records: [
        try FileSearchRecord(
          rootPath: "/repo",
          absolutePath: "/repo/README.md",
          kind: .file,
          generation: generation
        )
      ]
    )

    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    #expect(summary.rowCounts["file_tree_index"] == 1)
    #expect(summary.rowCounts["search_records"] == 1)
    #expect(summary.schemaVersion == DatabaseMigration.defaultMigrations.map(\.version).max())
  }
}
