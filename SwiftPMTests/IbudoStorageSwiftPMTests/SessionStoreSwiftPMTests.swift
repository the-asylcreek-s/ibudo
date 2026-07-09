import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SessionStore")
struct SessionStoreSwiftPMTests {
  @Test
  func migrationCreatesWorkspaceSessionColumnsAndTable() throws {
    let database = try StorageTestFixture.migratedDatabase()

    let windowColumns = try columns(in: database, tableName: "session_windows")
    let workspaceTabColumns = try columns(in: database, tableName: "session_workspace_tabs")
    let workspaceColumns = try columns(in: database, tableName: "session_workspaces")
    let workspaceIndexes = try indexes(in: database, tableName: "session_workspaces")
    let workspaceTabIndexes = try indexes(in: database, tableName: "session_workspace_tabs")

    #expect(windowColumns.contains("selected_workspace_id"))
    #expect(workspaceTabColumns.contains("workspace_id"))
    #expect(workspaceColumns.contains("id"))
    #expect(workspaceColumns.contains("window_id"))
    #expect(workspaceColumns.contains("position"))
    #expect(workspaceColumns.contains("payload"))
    #expect(workspaceColumns.contains("updated_at"))
    #expect(workspaceIndexes.contains("idx_session_workspaces_window_position"))
    #expect(workspaceTabIndexes.contains("idx_session_workspace_tabs_workspace_position"))
  }

  @Test
  func migrationBackfillsLegacyRowsIntoBaseWorkspaceWithoutRewritingPayloads() throws {
    let database = try migratedDatabaseWithoutWorkspaceSessionSchema()
    let legacyWindowPayload = #"{"version":1,"selectedWorkspaceTabID":"tab-b"}"#
    let legacyTabAPayload = #"{"version":1,"workspaceTabID":"tab-a"}"#
    let legacyTabBPayload = #"{"version":1,"workspaceTabID":"tab-b"}"#
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["main-window", legacyWindowPayload, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspace_tabs (id, window_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?), (?, ?, ?, ?, ?)
          """,
        arguments: [
          "tab-a", "main-window", 0, legacyTabAPayload, "2026-01-01T00:00:01Z",
          "tab-b", "main-window", 1, legacyTabBPayload, "2026-01-01T00:00:02Z",
        ]
      )
    }

    _ = try MigrationRunner(migrations: [.workspaceSessionSchema]).migrate(database)
    let stored = try SessionStore(database: database).currentSessionRows()
    let basePayload = try jsonObject(stored.workspaces[0].payload)

    #expect(stored.windows.map(\.selectedWorkspaceID) == ["base"])
    #expect(stored.windows.map(\.payload) == [legacyWindowPayload])
    #expect(stored.workspaceTabs.map(\.workspaceID) == ["base", "base"])
    #expect(stored.workspaceTabs.map(\.payload) == [legacyTabAPayload, legacyTabBPayload])
    #expect(stored.workspaces.map(\.id) == ["base"])
    #expect(stored.workspaces[0].windowID == "main-window")
    #expect(stored.workspaces[0].position == 0)
    #expect(basePayload["workspaceID"] as? String == "base")
    #expect(basePayload["name"] as? String == "base")
    #expect(basePayload["isDefault"] as? Bool == true)
    #expect(basePayload["selectedWorkspaceTabID"] as? String == "tab-b")
    #expect(basePayload["createdAt"] as? String == "2026-01-01T00:00:02Z")
    #expect(basePayload["updatedAt"] as? String == "2026-01-01T00:00:02Z")
  }

  @Test
  func migrationBackfillsMalformedLegacyWindowPayloadUsingFirstWorkspaceTab() throws {
    let database = try migratedDatabaseWithoutWorkspaceSessionSchema()
    let malformedWindowPayload = #"{"version":1,"selectedWorkspaceTabID":"tab-b""#
    let legacyTabAPayload = #"{"version":1,"workspaceTabID":"tab-a"}"#
    let legacyTabBPayload = #"{"version":1,"workspaceTabID":"tab-b"}"#
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["main-window", malformedWindowPayload, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspace_tabs (id, window_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?), (?, ?, ?, ?, ?)
          """,
        arguments: [
          "tab-a", "main-window", 0, legacyTabAPayload, "2026-01-01T00:00:01Z",
          "tab-b", "main-window", 1, legacyTabBPayload, "2026-01-01T00:00:02Z",
        ]
      )
    }

    _ = try MigrationRunner(migrations: [.workspaceSessionSchema]).migrate(database)
    let stored = try SessionStore(database: database).currentSessionRows()
    let basePayload = try jsonObject(stored.workspaces[0].payload)

    #expect(stored.windows.map(\.payload) == [malformedWindowPayload])
    #expect(stored.workspaceTabs.map(\.payload) == [legacyTabAPayload, legacyTabBPayload])
    #expect(basePayload["selectedWorkspaceTabID"] as? String == "tab-a")
  }

  @Test
  func migrationBackfillsBaseWorkspaceForLegacyWindowWithoutTabs() throws {
    let database = try migratedDatabaseWithoutWorkspaceSessionSchema()
    let legacyWindowPayload = #"{"version":1,"selectedWorkspaceTabID":"missing-tab"}"#
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["main-window", legacyWindowPayload, "2026-01-01T00:00:00.123Z"]
      )
    }

    _ = try MigrationRunner(migrations: [.workspaceSessionSchema]).migrate(database)
    let stored = try SessionStore(database: database).currentSessionRows()
    let basePayload = try jsonObject(try #require(stored.workspaces.first?.payload))

    #expect(stored.windows.map(\.selectedWorkspaceID) == ["base"])
    #expect(stored.workspaces.map(\.id) == ["base"])
    #expect((basePayload["selectedWorkspaceTabID"] as? String) == nil)
    #expect(basePayload["createdAt"] as? String == "2026-01-01T00:00:00.123Z")
    #expect(basePayload["updatedAt"] as? String == "2026-01-01T00:00:00.123Z")
  }

  @Test
  func replaceCurrentSessionWritesInspectableRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    let transactionTime = Date(timeIntervalSince1970: 42)

    try store.replaceCurrentSession(snapshot, updatedAt: transactionTime)
    let stored = try store.currentSessionRows()

    #expect(stored.windows.count == 1)
    #expect(stored.windows.map(\.selectedWorkspaceID) == ["base"])
    #expect(stored.workspaces.map(\.id) == ["base"])
    #expect(stored.workspaceTabs.map(\.id) == ["tab-a", "tab-b"])
    #expect(stored.workspaceTabs.map(\.workspaceID) == ["base", "base"])
    #expect(stored.paneTabs.map(\.id) == ["pane-a", "pane-b"])
    #expect(stored.layoutSnapshots.map(\.workspaceTabID) == ["tab-a", "tab-b"])
    #expect(stored.layoutSnapshots.first?.layoutVersion == 1)
    #expect(stored.updatedAt == transactionTime)
    #expect(stored.windows.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.workspaces.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.workspaceTabs.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.paneTabs.allSatisfy { $0.updatedAt == transactionTime })
    #expect(stored.layoutSnapshots.allSatisfy { $0.updatedAt == transactionTime })
  }

  @Test
  func replaceCurrentSessionReplacesRowsInOneSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    try store.replaceCurrentSession(.fixture(), updatedAt: Date(timeIntervalSince1970: 1))

    var replacement = SessionRowSnapshot.fixture(updatedAt: Date(timeIntervalSince1970: 2))
    replacement.workspaceTabs.removeLast()
    replacement.paneTabs.removeLast()
    replacement.layoutSnapshots.removeLast()

    try store.replaceCurrentSession(replacement, updatedAt: replacement.updatedAt)
    let stored = try store.currentSessionRows()

    #expect(stored.workspaceTabs.map(\.id) == ["tab-a"])
    #expect(stored.workspaces.map(\.id) == ["base"])
    #expect(stored.paneTabs.map(\.id) == ["pane-a"])
    #expect(stored.layoutSnapshots.map(\.workspaceTabID) == ["tab-a"])
  }

  @Test
  func databaseSummaryReportsSessionRowCounts() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()
    let store = SessionStore(database: result.database)
    let snapshot = SessionRowSnapshot.fixture()

    try store.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    #expect(summary.rowCounts["session_windows"] == 1)
    #expect(summary.rowCounts["session_workspaces"] == 1)
    #expect(summary.rowCounts["session_workspace_tabs"] == 2)
    #expect(summary.rowCounts["session_pane_tabs"] == 2)
    #expect(summary.rowCounts["session_layout_snapshots"] == 2)
  }

  @Test
  func replaceCurrentSessionRollsBackWhenReplacementViolatesConstraints() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let original = SessionRowSnapshot.fixture(updatedAt: Date(timeIntervalSince1970: 1))
    try store.replaceCurrentSession(original, updatedAt: original.updatedAt)

    var invalid = SessionRowSnapshot.fixture(updatedAt: Date(timeIntervalSince1970: 2))
    invalid.workspaces = [
      invalid.workspaces[0],
      invalid.workspaces[0],
    ]

    #expect(throws: Error.self) {
      try store.replaceCurrentSession(invalid, updatedAt: invalid.updatedAt)
    }

    #expect(try store.currentSessionRows().workspaceTabs.map(\.id) == ["tab-a", "tab-b"])
    #expect(try store.currentSessionRows().workspaces.map(\.id) == ["base"])
  }

  @Test
  func resetSessionRestoreClearsOnlySessionTables() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let bootstrapResult = try bootstrapper.bootstrap()
    let database = bootstrapResult.database
    let store = SessionStore(database: database)
    try seedAllKnownNonSessionTables(database)
    try store.replaceCurrentSession(.fixture(), updatedAt: Date(timeIntervalSince1970: 1))
    let summaryBeforeReset = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    try store.resetSessionRestore()
    let stored = try store.currentSessionRows()
    let summaryAfterReset = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )

    #expect(stored.windows.isEmpty)
    #expect(stored.workspaces.isEmpty)
    #expect(stored.workspaceTabs.isEmpty)
    #expect(stored.paneTabs.isEmpty)
    #expect(stored.layoutSnapshots.isEmpty)
    for tableName in DatabaseSummaryStore.defaultKnownTables
    where !tableName.hasPrefix("session_") {
      #expect(summaryAfterReset.rowCounts[tableName] == summaryBeforeReset.rowCounts[tableName])
    }
  }

  @Test
  func currentSessionRowsToleratesMalformedWorkspaceTimestampsForRestoreRecovery() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    try store.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE session_workspaces SET updated_at = ? WHERE id = ?",
        arguments: ["not-a-date", "base"]
      )
    }

    let stored = try store.currentSessionRows()

    #expect(
      stored.workspaces.first { $0.id == "base" }?.updatedAt == Date(timeIntervalSince1970: 0))
  }

  @Test
  func currentSessionRowsToleratesMalformedTimestampsForRestoreRecovery() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    try store.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE session_workspace_tabs SET updated_at = ? WHERE id = ?",
        arguments: ["not-a-date", "tab-a"]
      )
    }

    let stored = try store.currentSessionRows()

    #expect(
      stored.workspaceTabs.first { $0.id == "tab-a" }?.updatedAt == Date(timeIntervalSince1970: 0))
  }

  @Test
  func currentSessionRowsParsesNonFractionalISOTimestamps() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    try store.replaceCurrentSession(snapshot, updatedAt: snapshot.updatedAt)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE session_workspace_tabs SET updated_at = ? WHERE id = ?",
        arguments: ["2026-01-01T00:00:00Z", "tab-a"]
      )
    }

    let stored = try store.currentSessionRows()

    #expect(
      stored.workspaceTabs.first { $0.id == "tab-a" }?.updatedAt
        == Date(timeIntervalSince1970: 1_767_225_600))
  }

  private func seedAllKnownNonSessionTables(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO storage_recovery_events (
            id, original_path, moved_path, reason, metadata_path, created_at
          ) VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "recovery-1", "/old.sqlite", "/new.sqlite", "test", "/meta.json", "2026-01-01T00:00:00Z",
        ]
      )
      try db.execute(
        sql:
          "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["snippet-1", "Snippet", "Body", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO activity_events (
            id, occurred_at, category, event_type, severity, status, summary,
            metadata, attention_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "event-1", "2026-01-01T00:00:00Z", "system", "system.test", "info",
          "succeeded", "Preserved", "{}", "none",
        ]
      )
      try db.execute(
        sql:
          "INSERT INTO notification_records (id, kind, payload, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["notification-1", "test", "{}", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES (?, ?, ?)",
        arguments: ["diagnostics.copy_action_context", 1, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql:
          "INSERT INTO recent_locations (id, kind, path, payload, last_used_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["recent-1", "directory", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO git_repo_cache (repo_root, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql:
          "INSERT INTO github_cache (cache_key, payload, expires_at, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["gh-1", "{}", "2026-01-02T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
    }
    let root = try FileSearchRootIdentity(
      workspaceID: "workspace-1",
      workspaceTabID: "tab-1",
      rootPath: "/repo",
      sourcePaneContentID: "pane-1"
    )
    let generation = root.indexGeneration
    let store = FileSearchIndexStore(database: database)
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
  }

  private func migratedDatabaseWithoutWorkspaceSessionSchema() throws -> AppDatabase {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: [
      .initialSchema, .commandUsageSchema, .activityEventsSchema,
    ]).migrate(database)
    return database
  }

  private func columns(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(tableName))")
        .compactMap { $0["name"] as String? }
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

  private func jsonObject(_ payload: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
  }
}

extension SessionWorkspaceRow {
  static func fixture(updatedAt: Date = Date(timeIntervalSince1970: 1)) -> SessionWorkspaceRow {
    SessionWorkspaceRow(
      id: "base",
      windowID: "main-window",
      position: 0,
      payload:
        #"{"version":1,"workspaceID":"base","name":"base","isDefault":true,"selectedWorkspaceTabID":"tab-a"}"#,
      updatedAt: updatedAt
    )
  }
}

extension SessionRowSnapshot {
  static func fixture(updatedAt: Date = Date(timeIntervalSince1970: 1)) -> SessionRowSnapshot {
    SessionRowSnapshot(
      windows: [
        SessionWindowRow(
          id: "main-window",
          selectedWorkspaceID: "base",
          payload: #"{"version":1,"selectedWorkspaceTabID":"tab-a"}"#,
          updatedAt: updatedAt
        )
      ],
      workspaces: [
        .fixture(updatedAt: updatedAt)
      ],
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: "tab-a",
          windowID: "main-window",
          workspaceID: "base",
          position: 0,
          payload: #"{"version":1,"workspaceTabID":"tab-a"}"#,
          updatedAt: updatedAt
        ),
        SessionWorkspaceTabRow(
          id: "tab-b",
          windowID: "main-window",
          workspaceID: "base",
          position: 1,
          payload: #"{"version":1,"workspaceTabID":"tab-b"}"#,
          updatedAt: updatedAt
        ),
      ],
      paneTabs: [
        SessionPaneTabRow(
          id: "pane-a",
          workspaceTabID: "tab-a",
          position: 0,
          kind: "terminal",
          payload: #"{"version":1,"paneContentID":"pane-a"}"#,
          updatedAt: updatedAt
        ),
        SessionPaneTabRow(
          id: "pane-b",
          workspaceTabID: "tab-b",
          position: 0,
          kind: "terminal",
          payload: #"{"version":1,"paneContentID":"pane-b"}"#,
          updatedAt: updatedAt
        ),
      ],
      layoutSnapshots: [
        SessionLayoutSnapshotRow(
          workspaceTabID: "tab-a",
          layoutVersion: 1,
          payload: #"{"version":1,"workspaceTabID":"tab-a","layoutState":{"version":1}}"#,
          updatedAt: updatedAt
        ),
        SessionLayoutSnapshotRow(
          workspaceTabID: "tab-b",
          layoutVersion: 1,
          payload: #"{"version":1,"workspaceTabID":"tab-b","layoutState":{"version":1}}"#,
          updatedAt: updatedAt
        ),
      ],
      updatedAt: updatedAt
    )
  }
}
