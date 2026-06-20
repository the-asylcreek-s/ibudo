import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SessionStore")
struct SessionStoreSwiftPMTests {
  @Test
  func replaceCurrentSessionWritesInspectableRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SessionStore(database: database)
    let snapshot = SessionRowSnapshot.fixture()
    let transactionTime = Date(timeIntervalSince1970: 42)

    try store.replaceCurrentSession(snapshot, updatedAt: transactionTime)
    let stored = try store.currentSessionRows()

    #expect(stored.windows.count == 1)
    #expect(stored.workspaceTabs.map(\.id) == ["tab-a", "tab-b"])
    #expect(stored.paneTabs.map(\.id) == ["pane-a", "pane-b"])
    #expect(stored.layoutSnapshots.map(\.workspaceTabID) == ["tab-a", "tab-b"])
    #expect(stored.layoutSnapshots.first?.layoutVersion == 1)
    #expect(stored.updatedAt == transactionTime)
    #expect(stored.windows.allSatisfy { $0.updatedAt == transactionTime })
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
    invalid.workspaceTabs = [
      invalid.workspaceTabs[0],
      invalid.workspaceTabs[0],
    ]

    #expect(throws: Error.self) {
      try store.replaceCurrentSession(invalid, updatedAt: invalid.updatedAt)
    }

    #expect(try store.currentSessionRows().workspaceTabs.map(\.id) == ["tab-a", "tab-b"])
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
    #expect(stored.workspaceTabs.isEmpty)
    #expect(stored.paneTabs.isEmpty)
    #expect(stored.layoutSnapshots.isEmpty)
    for tableName in DatabaseSummaryStore.defaultKnownTables
      where !tableName.hasPrefix("session_")
    {
      #expect(summaryAfterReset.rowCounts[tableName] == summaryBeforeReset.rowCounts[tableName])
    }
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

    #expect(stored.workspaceTabs.first { $0.id == "tab-a" }?.updatedAt == Date(timeIntervalSince1970: 0))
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

    #expect(stored.workspaceTabs.first { $0.id == "tab-a" }?.updatedAt == Date(timeIntervalSince1970: 1_767_225_600))
  }

  private func seedAllKnownNonSessionTables(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO storage_recovery_events (
            id, original_path, moved_path, reason, metadata_path, created_at
          ) VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: ["recovery-1", "/old.sqlite", "/new.sqlite", "test", "/meta.json", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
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
        sql: "INSERT INTO notification_records (id, kind, payload, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["notification-1", "test", "{}", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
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
}

extension SessionRowSnapshot {
  static func fixture(updatedAt: Date = Date(timeIntervalSince1970: 1)) -> SessionRowSnapshot {
    SessionRowSnapshot(
      windows: [
        SessionWindowRow(
          id: "main-window",
          payload: #"{"version":1,"selectedWorkspaceTabID":"tab-a"}"#,
          updatedAt: updatedAt
        )
      ],
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: "tab-a",
          windowID: "main-window",
          position: 0,
          payload: #"{"version":1,"workspaceTabID":"tab-a"}"#,
          updatedAt: updatedAt
        ),
        SessionWorkspaceTabRow(
          id: "tab-b",
          windowID: "main-window",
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
