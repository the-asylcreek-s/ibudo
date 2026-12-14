import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

struct ClientDatabaseSwiftPMTests {
  private let action = ActionID("viewer.fixture")

  @Test
  func corruptDatabaseIsPreservedAndReplacedBeforeLaunchComposition() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let garbage = Data("not a SQLite database".utf8)
    try garbage.write(to: clientURL)

    var backup: URL?
    let clientDatabase = try ClientDatabase.open(beside: hostURL) { backup = $0 }
    #expect(try DatabaseSummaryStore(clientDatabase: clientDatabase).launchSummary().tableCount == 2)
    let usage = CommandUsageStore(database: clientDatabase)
    try usage.recordUse(actionID: action)
    #expect(try usage.usageEntry(actionID: action)?.useCount == 1)

    let siblings = try FileManager.default.contentsOfDirectory(
      at: clientURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    let moved = try #require(siblings.first { $0.lastPathComponent.hasPrefix(ClientDatabase.fileName + ".recovered-") })
    #expect(try Data(contentsOf: moved) == garbage)
    #expect(backup?.resolvingSymlinksInPath() == moved.resolvingSymlinksInPath())
  }

  @Test
  func newerSchemaIsRefusedAndPreserved() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    let clientDatabase = try ClientDatabase.open(beside: hostURL)
    let newerVersion = try #require(ClientDatabase.migrations.last?.version) + 1
    try clientDatabase.queue.write { db in
      try db.execute(
        sql: "UPDATE schema_migrations SET version = ? WHERE version = (SELECT MAX(version) FROM schema_migrations)",
        arguments: [newerVersion])
    }
    try clientDatabase.close()

    #expect(throws: NewerDatabaseSchemaError.self) { try ClientDatabase.open(beside: hostURL) }
    // Opening a WAL database writes a scratch table, so compare the content, not the bytes.
    let preserved = try AppDatabase.open(at: clientURL)
    defer { try? preserved.close() }
    #expect(
      try preserved.queue.read { try Int.fetchOne($0, sql: "SELECT MAX(version) FROM schema_migrations") }
        == newerVersion)
    let siblings = try FileManager.default.contentsOfDirectory(
      at: clientURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    #expect(!siblings.contains { $0.lastPathComponent.contains(".recovered-") })
  }

  @Test
  func storageNamespacesUseDifferentClientDatabases() throws {
    let root = StorageTestFixture.temporaryDirectoryURL()
    let productionURL = root.appendingPathComponent("Ibudo/server.sqlite")
    let debugURL = root.appendingPathComponent("IbudoDebug/server.sqlite")
    let production = CommandUsageStore(database: try ClientDatabase.open(beside: productionURL))
    let debug = CommandUsageStore(database: try ClientDatabase.open(beside: debugURL))
    try production.recordUse(actionID: action)

    #expect(try production.usageEntry(actionID: action)?.useCount == 1)
    #expect(try debug.usageHistory(limit: 1).isEmpty)
  }

  @Test
  func removingFileSearchPersistenceKeepsOtherRows() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let clientURL = ClientDatabase.url(beside: hostURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let legacy = try AppDatabase.open(at: clientURL, usesWAL: true)
    _ = try MigrationRunner(migrations: Array(ClientDatabase.migrations.prefix(2))).migrate(legacy)
    try legacy.queue.write { db in
      try db.execute(sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES ('a', 3, '2026-01-01T00:00:00Z')")
      try db.execute(
        sql: "INSERT INTO github_cache (cache_key, payload, expires_at, updated_at) VALUES ('k', '{}', '2026-01-02T00:00:00Z', '2026-01-01T00:00:00Z')")
      try db.execute(sql: "INSERT INTO action_usage_daily (day, action_id, source, outcome, count) VALUES ('2026-01-01', 'a', 's', 'o', 1)")
      try db.execute(
        sql: """
          INSERT INTO file_tree_index (
            root_path, workspace_id, workspace_tab_id, source_pane_content_id,
            root_generation, index_generation, content_revision, status,
            summary_present, indexed_count, skipped_count, limited_count,
            max_depth_visited, elapsed_milliseconds, limit_reasons, updated_at
          ) VALUES ('/repo', 'w', 't', 'p', 1, 1, 1, 'ready', 1, 1, 0, 0, 1, 10, '[]', '2026-01-01T00:00:00Z')
          """)
      try db.execute(
        sql: """
          INSERT INTO search_records (
            id, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
            root_generation, index_generation, content_revision, absolute_path,
            relative_path, basename, kind, is_hidden, is_static_noise,
            normalized_name, normalized_relative_path, updated_at
          ) VALUES ('s', '/repo', 'w', 't', 'p', 1, 1, 1, '/repo/f', 'f', 'f', 'file', 0, 0, 'f', 'f', '2026-01-01T00:00:00Z')
          """)
    }
    try legacy.close()

    let database = try ClientDatabase.open(beside: hostURL)
    defer { try? database.close() }
    try database.queue.read { db throws -> Void in
      for table in ["search_records", "file_tree_index"] {
        #expect(try !db.tableExists(table))
      }
      #expect(
        try String.fetchAll(
          db, sql: "SELECT name FROM sqlite_master WHERE name LIKE 'idx_search_records%' OR name LIKE 'idx_file_tree_index%'"
        ).isEmpty)
      #expect(try Int.fetchOne(db, sql: "SELECT use_count FROM command_usage WHERE action_id = 'a'") == 3)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM github_cache") == 1)
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM action_usage_daily") == 1)
      #expect(try Int.fetchAll(db, sql: "SELECT version FROM schema_migrations ORDER BY version") == [1, 2, 3])
    }
  }

  @Test
  func openRemovesObsoleteFileSearchBacklogMarker() throws {
    let hostURL = StorageTestFixture.temporaryDirectoryURL().appendingPathComponent("server.sqlite")
    let marker = URL(fileURLWithPath: ClientDatabase.url(beside: hostURL).path + ".file-search-backlog-v1")
    try FileManager.default.createDirectory(
      at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("generation".utf8).write(to: marker)

    try ClientDatabase.open(beside: hostURL).close()

    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test
  func automaticVacuumCapsLiveBytes() {
    let pageSize = 4096
    let livePageLimit = 1024 * 1024 * 1024 / pageSize
    #expect(ClientDatabase.shouldVacuum(
      pageCount: 3 * livePageLimit, freePages: 2 * livePageLimit, pageSize: pageSize))
    #expect(!ClientDatabase.shouldVacuum(
      pageCount: 3 * livePageLimit + 1, freePages: 2 * livePageLimit, pageSize: pageSize))
    #expect(!ClientDatabase.shouldVacuum(
      pageCount: 2 * livePageLimit, freePages: livePageLimit, pageSize: pageSize))
  }
}
