import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("FileSearchIndexMigration")
struct FileSearchIndexMigrationSwiftPMTests {
  @Test
  func defaultMigrationsAppendMembershipInvalidationAfterVersionFive() {
    #expect(DatabaseMigration.defaultMigrations.map(\.version) == Array(1...12))
    #expect(
      DatabaseMigration.defaultMigrations.map(\.identifier)[5]
        == "006_file_search_index_membership_invalidation")
  }

  @Test
  func membershipInvalidationClearsOnlyVersionFiveDerivedRowsOnce() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: [
      .initialSchema,
      .commandUsageSchema,
      .activityEventsSchema,
      .workspaceSessionSchema,
      .fileSearchIndexSchema,
    ]).migrate(database)
    try seedVersionFiveRows(database)

    let before = try rowCounts(in: database)
    let tableDefinitions = try definitions(
      in: database,
      names: ["file_tree_index", "search_records"])
    let indexDefinitions = try definitions(
      in: database,
      names: [
        "idx_file_tree_index_root_path",
        "idx_file_tree_index_status",
        "idx_file_tree_index_generation",
        "idx_file_tree_index_updated_at",
        "idx_search_records_root_path",
        "idx_search_records_root_query",
        "idx_search_records_root_generation",
        "idx_search_records_root_hidden_noise",
        "idx_search_records_updated_at",
      ])
    #expect(tableDefinitions.count == 2)
    #expect(indexDefinitions.count == 9)

    let firstResult = try MigrationRunner(
      migrations: [.fileSearchIndexMembershipInvalidation]
    ).migrate(database)
    let secondResult = try MigrationRunner(
      migrations: [.fileSearchIndexMembershipInvalidation]
    ).migrate(database)
    let after = try rowCounts(in: database)

    for tableName in [
      "session_windows",
      "session_workspaces",
      "session_workspace_tabs",
      "snippets",
      "activity_events",
      "command_usage",
      "recent_locations",
      "git_repo_cache",
      "github_cache",
    ] {
      #expect(after[tableName] == before[tableName])
    }

    #expect(after["file_tree_index"] == 0)
    #expect(after["search_records"] == 0)
    #expect(firstResult.schemaVersion == 6)
    #expect(firstResult.appliedMigrations.map(\.version) == [6])
    #expect(secondResult.schemaVersion == 6)
    #expect(secondResult.appliedMigrations.isEmpty)
    #expect(
      try definitions(in: database, names: ["file_tree_index", "search_records"])
        == tableDefinitions)
    #expect(
      try definitions(in: database, names: Array(indexDefinitions.keys))
        == indexDefinitions)
  }

  @Test
  func snapshotCleanupRetainsLatestAttemptAndCompletedSnapshotAfterInterruption() async throws {
    let directory = StorageTestFixture.temporaryDirectoryURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("server.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    try seedVersionFiveRows(database)
    try await database.queue.write { db in
      // One live root with obsolete generations, its latest completed snapshot,
      // a queued attempt, and an index belonging to a closed tab.
      for generation in 2...10 {
        try db.execute(
          sql: """
            INSERT INTO file_tree_index
            SELECT root_path, workspace_id, ?, source_pane_content_id, ?, index_generation,
                   content_revision, ?, failure_reason, unavailable_reason, summary_present,
                   indexed_count, skipped_count, limited_count, max_depth_visited,
                   elapsed_milliseconds, limit_reasons, stale_reason, updated_at
            FROM file_tree_index WHERE root_generation = 1
            """,
          arguments: [
            generation == 10 ? "closed-tab" : "tab-1", generation,
            generation == 9 ? "queued" : "ready",
          ]
        )
      }
      try db.execute(sql: """
        WITH RECURSIVE files(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM files WHERE n < 150)
        INSERT INTO search_records
        SELECT 'file-' || n, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
               root_generation, index_generation, content_revision,
               root_path || '/file-' || n, 'file-' || n, 'file-' || n, 'file',
               NULL, NULL, 0, 0, 'file-' || n, 'file-' || n, updated_at
        FROM file_tree_index CROSS JOIN files WHERE status = 'ready'
        """)
      try db.execute(sql: """
        UPDATE search_records
        SET root_generation = 11
        WHERE root_generation = 8 AND id = 'file-1'
        """)
    }
    let cutoff = Date()
    let initialCleanup = FileSearchSnapshotCleanup(database: database, startedBefore: cutoff)
    #expect(try initialCleanup.pruneBatch(in: .snapshots, limit: 2) == [2.databaseValue])
    #expect(try initialCleanup.pruneBatch(in: .records, limit: 2) == [2.databaseValue])
    try await database.queue.read { db throws -> Void in
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_tree_index") == 8)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records WHERE root_generation = 11") == 1)
    }
    try database.close()

    let reopened = try AppDatabase.open(at: databaseURL)
    reopened.updateFileSearchMembership(from: try SessionStore(database: reopened).currentSessionRows())
    let resumedCleanup = FileSearchSnapshotCleanup(database: reopened, startedBefore: cutoff)
    await resumedCleanup.runOnce(databaseURL: databaseURL, databaseGeneration: "test-generation")
    try await reopened.queue.read { db throws -> Void in
      #expect(try Int.fetchAll(db, sql: "SELECT root_generation FROM file_tree_index ORDER BY 1") == [8, 9])
      #expect(try Int.fetchAll(db, sql: "SELECT DISTINCT root_generation FROM search_records") == [8])
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records") == 149)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM session_workspace_tabs") == 1)
    }
    let restoredContext = try FileTreeRootContext(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/repo",
      sourcePaneContentID: "pane-1", sourcePaneTitle: "", sourcePaneIndex: 0,
      sourcePaneHasNvimContext: false, isRemote: false,
      contextGeneration: FileTreeContextGeneration(1)
    )
    let restored = try #require(try FileSearchIndexStore(database: reopened)
      .latestSnapshotForRootScope(rootContext: restoredContext, limit: 150))
    #expect(restored.root.rootGeneration == restoredContext.contextGeneration)
    #expect(restored.records.count == 149)
    guard case .stale = restored.status else {
      Issue.record("A cache from a previous root generation must be revalidated")
      return
    }
    #expect(FileSearchSnapshotCleanup.isComplete(databaseURL: databaseURL, databaseGeneration: "test-generation"))
  }

  @Test
  func resettingRootInvalidatesSnapshotsBeforeBatchedRecordCleanup() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    try seedVersionFiveRows(database)
    try await database.queue.write { db in
      try db.execute(sql: "UPDATE search_records SET id = relative_path")
      try db.execute(sql: """
        WITH RECURSIVE files(n) AS (VALUES (2) UNION ALL SELECT n + 1 FROM files WHERE n < 150)
        INSERT INTO search_records
        SELECT 'file-' || n, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
               8, index_generation, content_revision,
               root_path || '/file-' || n, 'file-' || n, 'file-' || n, 'file',
               NULL, NULL, 0, 0, 'file-' || n, 'file-' || n, updated_at
        FROM file_tree_index CROSS JOIN files
        """)
      try db.execute(sql: """
        INSERT INTO file_tree_index
        SELECT root_path, workspace_id, workspace_tab_id, source_pane_content_id,
               8, index_generation, content_revision, status, failure_reason, unavailable_reason,
               summary_present, indexed_count, skipped_count, limited_count, max_depth_visited,
               elapsed_milliseconds, limit_reasons, stale_reason, updated_at
        FROM file_tree_index
        """)
    }
    let store = FileSearchIndexStore(database: database)
    let context = try restoredRootContext()
    let root = try #require(try store.latestSnapshotForRootScope(rootContext: context, limit: 10)).root

    try store.clearRootScope(root: root)

    #expect(try rowCounts(in: database)["file_tree_index"] == 0)
    #expect(try rowCounts(in: database)["search_records"] == 150)
    #expect(try store.latestSnapshotForRootScope(rootContext: context, limit: 10) == nil)
    #expect(try store.recordsForRoot(root: root, limit: 10).records.isEmpty)

    // A rebuild can reuse the exact identity before the reset sweep reaches its records.
    try store.upsertRootStatus(
      root: root, status: .queued,
      generation: root.indexGeneration, contentRevision: root.contentRevision
    )
    let queued = try #require(try store.latestSnapshotForRootScope(rootContext: context, limit: 10))
    #expect(queued.status == .queued)
    #expect(queued.records.isEmpty)

    var requests = database.fileSearchCleanupRequests.stream.makeAsyncIterator()
    let scope = try #require(await requests.next())
    let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: .distantFuture)
    var cursor = try cleanup.pruneBatch(in: .records, scope: scope)
    #expect(try rowCounts(in: database)["search_records"] == 86)
    let replacement = try FileSearchRecord(
      rootPath: root.rootPath, absolutePath: "/repo/rebuilt.swift", kind: .file,
      byteSize: nil, modificationDate: nil, generation: root.indexGeneration
    )
    try store.replaceRecords(root: root, generation: root.indexGeneration, records: [replacement])
    while let previous = cursor {
      cursor = try cleanup.pruneBatch(in: .records, after: previous, scope: scope)
    }
    #expect(try rowCounts(in: database)["search_records"] == 1)
    #expect(try store.recordsForRoot(root: root, limit: 10).records == [replacement])
  }

  @Test(arguments: [1, 2])
  func launchSweepKeepsHigherIndexGenerationWhenLowerGenerationFinishesLast(activeGeneration: Int) throws {
    let database = try StorageTestFixture.migratedDatabase()
    try seedVersionFiveRows(database)
    try database.queue.write { db in
      try db.execute(sql: "UPDATE search_records SET id = relative_path")
      try db.execute(sql: """
        INSERT INTO file_tree_index
        SELECT root_path, workspace_id, workspace_tab_id, source_pane_content_id,
               root_generation, 2, content_revision, status, failure_reason, unavailable_reason,
               summary_present, indexed_count, skipped_count, limited_count, max_depth_visited,
               elapsed_milliseconds, limit_reasons, stale_reason, updated_at
        FROM file_tree_index
        """)
      try db.execute(sql: """
        UPDATE file_tree_index SET updated_at = '2026-01-02T00:00:00Z'
        WHERE index_generation = 1
        """)
      try db.execute(sql: "UPDATE search_records SET index_generation = 2")
    }
    let store = FileSearchIndexStore(database: database)
    let context = try restoredRootContext(generation: activeGeneration)
    let beforeSweep = try #require(try store.latestSnapshotForRootScope(rootContext: context, limit: 10))
    #expect(beforeSweep.root.indexGeneration.rawValue == 2)

    let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: .distantFuture)
    _ = try cleanup.pruneBatch(in: .snapshots)
    _ = try cleanup.pruneBatch(in: .records)

    let afterSweep = try #require(try store.latestSnapshotForRootScope(rootContext: context, limit: 10))
    #expect(afterSweep.root == beforeSweep.root)
    #expect(afterSweep.status == beforeSweep.status)
    #expect(afterSweep.records == beforeSweep.records)
    #expect(try rowCounts(in: database)["file_tree_index"] == 1)
  }

  @Test
  func interruptedRevalidationRestoresCompletedRecordsWithQueuedIdentity() throws {
    let directory = StorageTestFixture.temporaryDirectoryURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("server.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    try seedVersionFiveRows(database)
    try database.queue.write { db in
      try db.execute(sql: "UPDATE search_records SET id = relative_path")
      try db.execute(sql: "UPDATE file_tree_index SET root_generation = 8, index_generation = 3")
      try db.execute(sql: "UPDATE search_records SET root_generation = 8, index_generation = 3")
    }
    let store = FileSearchIndexStore(database: database)
    let context = try restoredRootContext()
    let firstRestore = try #require(try store.latestSnapshotForRootScope(rootContext: context, limit: 10))
    #expect(firstRestore.status == .stale(.init(indexedCount: 1, maxDepthVisited: 1, elapsedMilliseconds: 10)))

    let queuedRoot = try FileSearchRootIdentity(
      workspaceID: context.workspaceID, workspaceTabID: context.workspaceTabID,
      rootPath: context.rootPath, sourcePaneContentID: context.sourcePaneContentID,
      rootGeneration: context.contextGeneration,
      indexGeneration: FileSearchIndexGeneration(1), contentRevision: FileSearchContentRevision(1)
    )
    try store.upsertRootStatus(
      root: queuedRoot, status: .queued,
      generation: queuedRoot.indexGeneration, contentRevision: queuedRoot.contentRevision
    )
    try database.close()
    let reopened = try AppDatabase.open(at: databaseURL)
    let reopenedStore = FileSearchIndexStore(database: reopened)
    let restored = try #require(try reopenedStore.latestSnapshotForRootScope(rootContext: context, limit: 10))
    #expect(restored.root == queuedRoot)
    #expect(restored.status == firstRestore.status)
    #expect(restored.records.map(\.relativePath) == ["file.swift"])
  }

  private func restoredRootContext(generation: Int = 1) throws -> FileTreeRootContext {
    try FileTreeRootContext(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/repo",
      sourcePaneContentID: "pane-1", contextGeneration: FileTreeContextGeneration(generation)
    )
  }

  @Test
  func committedMembershipEnqueuesClosedTabBacklogForBoundedPruning() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    try seedVersionFiveRows(database)
    try await database.queue.write { db in
      try db.execute(sql: """
        WITH RECURSIVE files(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM files WHERE n < 128)
        INSERT INTO search_records
        SELECT 'unrelated-' || n, root_path, workspace_id, 'other-tab', source_pane_content_id,
               root_generation, index_generation, content_revision,
               absolute_path, relative_path, basename, kind, byte_size, modification_date,
               is_hidden, is_static_noise, normalized_name, normalized_relative_path, updated_at
        FROM search_records CROSS JOIN files
        """)
      try db.execute(sql: """
        WITH RECURSIVE files(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM files WHERE n < 150)
        INSERT INTO search_records
        SELECT 'extra-' || n, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
               root_generation, index_generation, content_revision,
               root_path || '/file-' || n, 'file-' || n, 'file-' || n, 'file',
               NULL, NULL, 0, 0, 'file-' || n, 'file-' || n, updated_at
        FROM file_tree_index CROSS JOIN files
        """)
    }
    let session = SessionStore(database: database)
    var replacement = try session.currentSessionRows()
    database.updateFileSearchMembership(from: replacement)
    replacement.workspaceTabs.removeAll()
    database.updateFileSearchMembership(from: replacement)

    let beforeCleanup = try rowCounts(in: database)
    #expect(beforeCleanup["file_tree_index"] == 1)
    #expect(beforeCleanup["search_records"] == 279)

    var requests = database.fileSearchCleanupRequests.stream.makeAsyncIterator()
    let scope = try #require(await requests.next())
    let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: Date())
    _ = try cleanup.pruneBatch(in: .snapshots, scope: scope)
    let next = try #require(try cleanup.pruneBatch(in: .records, scope: scope))
    #expect(try rowCounts(in: database)["search_records"] == 215)

    var cursor = next
    while let next = try cleanup.pruneBatch(in: .records, after: cursor, scope: scope) {
      cursor = next
    }
    let after = try rowCounts(in: database)
    #expect(after["file_tree_index"] == 0)
    #expect(after["search_records"] == 128)
    #expect(after["session_workspaces"] == 1)
  }

  @Test
  func cancelledSweepDoesNotWriteCompletionMarker() async throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let database = try AppDatabase.open(at: databaseURL)
    let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: Date())
    await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      await cleanup.runOnce(databaseURL: databaseURL, databaseGeneration: "cancelled")
    }.value
    #expect(!FileSearchSnapshotCleanup.isComplete(
      databaseURL: databaseURL, databaseGeneration: "cancelled"))
  }

  @Test
  func migrationReplacesOnlyFileSearchDerivedTables() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: [
      .initialSchema,
      .commandUsageSchema,
      .activityEventsSchema,
      .workspaceSessionSchema,
    ]).migrate(database)
    try seedLegacyRows(database)

    let before = try rowCounts(in: database)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let after = try rowCounts(in: database)

    for tableName in [
      "session_windows",
      "session_workspaces",
      "session_workspace_tabs",
      "snippets",
      "activity_events",
      "command_usage",
      "recent_locations",
      "git_repo_cache",
      "github_cache",
    ] {
      #expect(after[tableName] == before[tableName])
    }

    #expect(after["file_tree_index"] == 0)
    #expect(after["search_records"] == 0)
    #expect(try columns(in: database, tableName: "file_tree_index").contains("status"))
    #expect(try columns(in: database, tableName: "file_tree_index").contains("summary_present"))
    #expect(try columns(in: database, tableName: "search_records").contains("normalized_relative_path"))
    #expect(try primaryKeyColumns(in: database, tableName: "file_tree_index") == [
      "workspace_id",
      "workspace_tab_id",
      "root_path",
      "source_pane_content_id",
      "root_generation",
      "index_generation",
      "content_revision",
    ])
    #expect(try primaryKeyColumns(in: database, tableName: "search_records") == [
      "workspace_id",
      "workspace_tab_id",
      "root_path",
      "source_pane_content_id",
      "root_generation",
      "index_generation",
      "content_revision",
      "id",
    ])
    #expect(try indexes(in: database, tableName: "file_tree_index").contains("idx_file_tree_index_root_path"))
    #expect(try indexes(in: database, tableName: "search_records").contains("idx_search_records_root_query"))
  }

  private func seedLegacyRows(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["window-1", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspaces (id, window_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?)
          """,
        arguments: ["workspace-1", "window-1", 0, "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: ["tab-1", "window-1", "workspace-1", 0, "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["snippet-1", "Snippet", "Body", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO activity_events (
            id, occurred_at, category, event_type, severity, status, summary, metadata, attention_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "event-1", "2026-01-01T00:00:00Z", "system", "system.test", "info",
          "succeeded", "Preserved", "{}", "none",
        ]
      )
      try db.execute(
        sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES (?, ?, ?)",
        arguments: ["diagnostics.copy_action_context", 1, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO recent_locations (id, kind, path, payload, last_used_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["recent-1", "directory", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO git_repo_cache (repo_root, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO github_cache (cache_key, payload, expires_at, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["gh-1", "{}", "2026-01-02T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO file_tree_index (id, root_path, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["tree-1", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO search_records (id, scope, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["search-1", "repo", "{}", "2026-01-01T00:00:00Z"]
      )
    }
  }

  private func seedVersionFiveRows(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["window-1", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspaces (id, window_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?)
          """,
        arguments: ["workspace-1", "window-1", 0, "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: ["tab-1", "window-1", "workspace-1", 0, "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(sql: """
        INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at)
        VALUES ('pane-1', 'tab-1', 0, 'terminal', '{}', '2026-01-01T00:00:00Z')
        """)
      try db.execute(
        sql: "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["snippet-1", "Snippet", "Body", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO activity_events (
            id, occurred_at, category, event_type, severity, status, summary, metadata, attention_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "event-1", "2026-01-01T00:00:00Z", "system", "system.test", "info",
          "succeeded", "Preserved", "{}", "none",
        ]
      )
      try db.execute(
        sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES (?, ?, ?)",
        arguments: ["diagnostics.copy_action_context", 1, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO recent_locations (id, kind, path, payload, last_used_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["recent-1", "directory", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO git_repo_cache (repo_root, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO github_cache (cache_key, payload, expires_at, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["gh-1", "{}", "2026-01-02T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO file_tree_index (
            root_path, workspace_id, workspace_tab_id, source_pane_content_id,
            root_generation, index_generation, content_revision, status,
            summary_present, indexed_count, skipped_count, limited_count,
            max_depth_visited, elapsed_milliseconds, limit_reasons, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "/repo", "workspace-1", "tab-1", "pane-1", 1, 1, 1, "ready",
          1, 1, 0, 0, 1, 10, "[]", "2026-01-01T00:00:00Z",
        ]
      )
      try db.execute(
        sql: """
          INSERT INTO search_records (
            id, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
            root_generation, index_generation, content_revision, absolute_path,
            relative_path, basename, kind, is_hidden, is_static_noise,
            normalized_name, normalized_relative_path, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "search-1", "/repo", "workspace-1", "tab-1", "pane-1", 1, 1, 1,
          "/repo/file.swift", "file.swift", "file.swift", "file", 0, 0,
          "file.swift", "file.swift", "2026-01-01T00:00:00Z",
        ]
      )
    }
  }

  private func rowCounts(in database: AppDatabase) throws -> [String: Int] {
    try database.queue.read { db in
      var counts: [String: Int] = [:]
      for tableName in DatabaseSummaryStore.defaultKnownTables {
        guard try db.tableExists(tableName) else {
          continue
        }
        counts[tableName] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(tableName)") ?? 0
      }
      return counts
    }
  }

  private func columns(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(tableName))").compactMap {
        $0["name"] as String?
      }
    }
  }

  private func indexes(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT name FROM sqlite_master
          WHERE type = 'index' AND tbl_name = ?
          ORDER BY name
          """,
        arguments: [tableName]
      )
    }
  }

  private func definitions(in database: AppDatabase, names: [String]) throws -> [String: String] {
    try database.queue.read { db in
      let questionMarks = names.map { _ in "?" }.joined(separator: ", ")
      let rows = try Row.fetchAll(
        db,
        sql: "SELECT name, sql FROM sqlite_master WHERE name IN (\(questionMarks))",
        arguments: StatementArguments(names)
      )
      return Dictionary(uniqueKeysWithValues: rows.compactMap { row in
        guard let name = row["name"] as String?, let sql = row["sql"] as String? else {
          return nil
        }
        return (name, sql)
      })
    }
  }

  private func primaryKeyColumns(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(tableName))")
        .filter { ($0["pk"] as Int? ?? 0) > 0 }
        .sorted {
          let left: Int = $0["pk"]
          let right: Int = $1["pk"]
          return left < right
        }
        .compactMap { $0["name"] as String? }
    }
  }
}
