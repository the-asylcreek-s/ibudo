import Foundation
import GRDB
import IbudoCore
import os
import Testing

@testable import IbudoStorage

@Suite(.serialized)
struct FileSearchSnapshotCleanupSwiftPMTests {
  @Test
  func launchSweepDrainsLargeBacklogWhileOtherWritesInterleave() async throws {
    try await withDatabase { database, url in
      let count = 200_000
      for generation in 1...4 {
        try await seedRecords(database, generation: generation, count: count / 4)
      }
      try await database.queue.write { db in
        try db.execute(sql: "CREATE TABLE write_probe (remaining INTEGER NOT NULL)")
      }
      let clock = ContinuousClock()
      let longestTransaction = OSAllocatedUnfairLock(initialState: Duration.zero)
      let transactions = OSAllocatedUnfairLock(initialState: 0)
      try await database.queue.writeWithoutTransaction { db in
        var transactionStarted: ContinuousClock.Instant?
        db.trace(options: [.statement, .profile]) { event in
          if case .statement(let statement) = event, statement.sql == "BEGIN IMMEDIATE TRANSACTION" {
            transactionStarted = clock.now
            transactions.withLock { $0 += 1 }
          }
          if case .profile(let statement, _) = event, statement.sql == "COMMIT TRANSACTION",
            let started = transactionStarted
          {
            let duration = started.duration(to: clock.now)
            longestTransaction.withLock { $0 = max($0, duration) }
            transactionStarted = nil
          }
        }
      }
      let start = clock.now
      let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: .now)
      async let sweep: Void = cleanup.runOnce(databaseURL: url, databaseGeneration: "test")
      var remaining = count
      var interleaved = false
      while remaining > 0 && start.duration(to: clock.now) < .seconds(30) {
        try await Task.sleep(for: .milliseconds(20))
        remaining = try await database.queue.writeWithoutTransaction { db in
          // Find the first remaining row via the rowid index. The fixture has contiguous rowids.
          let first = try Int.fetchOne(db, sql: "SELECT rowid FROM search_records ORDER BY rowid LIMIT 1")
          let remaining = first.map { count - $0 + 1 } ?? 0
          try db.execute(sql: "INSERT INTO write_probe VALUES (?)", arguments: [remaining])
          return remaining
        }
        interleaved = interleaved || (remaining > 0 && remaining < count)
      }
      await sweep
      let elapsed = start.duration(to: clock.now).components
      let rate = Double(count) / (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
      let longest = longestTransaction.withLock { $0 }
      let batches = transactions.withLock { $0 }
      print("Backlog cleanup: \(Int(rate)) rows/s, \(batches) transactions, longest \(longest)")
      #expect(try await database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_records") == 0
      })
      #expect(interleaved)
      #expect(longest > .zero)
      // Only cleanup opens immediate transactions here. 64-row batches needed 3,125 of them for these rows.
      #expect(batches < count / 500)
    }
  }

  @Test
  func completedReplacementPrunesItsPreviousGenerationDuringLaunchBacklog() async throws {
    try await withDatabase { database, url in
      let current = try root(generation: 3)
      try await seedRecords(database, generation: 1, count: 300_000)
      try await seedRecords(database, generation: 2, count: 50_000)
      try await database.queue.write { db in
        try db.execute(sql: """
          INSERT INTO session_windows (id, payload, updated_at) VALUES ('window-1', '{}', '');
          INSERT INTO session_workspaces (id, window_id, position, payload, updated_at)
          VALUES ('workspace-1', 'window-1', 0, '{}', '');
          INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at)
          VALUES ('tab-1', 'window-1', 'workspace-1', 0, '{}', '');
          INSERT INTO file_tree_index (
            root_path, workspace_id, workspace_tab_id, source_pane_content_id,
            root_generation, index_generation, content_revision, status, summary_present,
            indexed_count, skipped_count, limited_count, max_depth_visited,
            elapsed_milliseconds, limit_reasons, updated_at
          ) VALUES ('/repo', 'workspace-1', 'tab-1', 'pane-1', 1, 2, 0, 'ready', 1,
                    50000, 0, 0, 0, 0, '[]', '2000-01-01T00:00:00.000Z')
          """)
      }
      let cutoff = Date.now
      let cleanup = FileSearchSnapshotCleanup(database: database, startedBefore: cutoff)
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { await cleanup.run(databaseURL: url, databaseGeneration: "test") }
        defer { group.cancelAll() }

        // Use the same queued -> replace -> ready sequence as the rebuild coordinator.
        let store = FileSearchIndexStore(database: database)
        try setStatus(store, root: current, status: .queued)
        let replacement = try FileSearchRecord(
          rootPath: "/repo", absolutePath: "/repo/latest", kind: .file,
          byteSize: nil, modificationDate: nil, generation: current.indexGeneration)
        try store.replaceRecords(root: current, generation: current.indexGeneration, records: [replacement])
        try setStatus(store, root: current, status: .ready(FileSearchIndexSummary()))

        let clock = ContinuousClock()
        let started = clock.now
        var (remaining, backlog) = try await recordCounts(database)
        while remaining > 0 && started.duration(to: clock.now) < .seconds(30) {
          try await Task.sleep(for: .milliseconds(20))
          (remaining, backlog) = try await recordCounts(database)
        }
        let elapsed = started.duration(to: clock.now)
        print("Replacement cleanup: \(remaining) superseded rows and \(backlog) backlog rows after \(elapsed)")
        #expect(remaining == 0)
        // The ordering is the point: the replaced generation is gone while older rows are still draining.
        #expect(backlog > 0)
        #expect(try store.recordsForRoot(root: current, limit: 1).records == [replacement])
      }
    }
  }

  private func withDatabase(
    _ run: (AppDatabase, URL) async throws -> Void
  ) async throws {
    let directory = StorageTestFixture.temporaryDirectoryURL()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("ibudo.sqlite")
    let database = try AppDatabase.open(at: url)
    defer { try? database.close() }
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    try await run(database, url)
  }

  private func root(generation: Int) throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/repo",
      sourcePaneContentID: "pane-1", rootGeneration: FileTreeContextGeneration(1),
      indexGeneration: FileSearchIndexGeneration(generation))
  }

  private func setStatus(
    _ store: FileSearchIndexStore, root: FileSearchRootIdentity, status: FileSearchIndexStatus
  ) throws {
    try store.upsertRootStatus(
      root: root, status: status, generation: root.indexGeneration,
      contentRevision: root.contentRevision)
  }

  private func seedRecords(_ database: AppDatabase, generation: Int, count: Int) async throws {
    try await database.queue.write { db in
      // Tree scans may insert paths in directory enumeration order, which need not match index order.
      try db.execute(sql: """
        WITH RECURSIVE files(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM files WHERE n < ?1),
        filenames(name) AS (
          SELECT printf('file-%06d.swift', (n * 131071) % ?1) FROM files
        )
        INSERT INTO search_records (
          id, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
          root_generation, index_generation, content_revision, absolute_path, relative_path,
          basename, kind, is_hidden, is_static_noise, normalized_name, normalized_relative_path, updated_at
        )
        SELECT name, '/repo', 'workspace-1', 'tab-1', 'pane-1', 1, ?2, 0,
               '/repo/' || name, name, name, 'file', 0, 0,
               name, name, '2000-01-01T00:00:00.000Z'
        FROM filenames
        """, arguments: [count, generation])
    }
  }

  /// Rows left of the superseded generation 2 and of the older generation 1, from one read.
  private func recordCounts(_ database: AppDatabase) async throws -> (superseded: Int, backlog: Int) {
    try await database.queue.read { db in
      let count = { (generation: Int) in
        try Int.fetchOne(db, sql: """
          SELECT COUNT(*) FROM search_records
          WHERE workspace_id = 'workspace-1' AND workspace_tab_id = 'tab-1'
            AND root_path = '/repo' AND source_pane_content_id = 'pane-1'
            AND root_generation = 1 AND index_generation = ?
          """, arguments: [generation]) ?? 0
      }
      return (try count(2), try count(1))
    }
  }
}
