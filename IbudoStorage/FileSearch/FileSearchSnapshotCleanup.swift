import Foundation
import GRDB
import OSLog

public struct FileSearchSnapshotCleanup: Sendable {
  private let database: AppDatabase
  private let cutoff: String

  public init(database: AppDatabase, startedBefore: Date) {
    self.database = database
    self.cutoff = FileSearchIndexRowCodec.timestampFormatter().string(from: startedBefore)
  }

  public func runOnce(databaseURL: URL, databaseGeneration: String) async {
    guard !Self.isComplete(databaseURL: databaseURL, databaseGeneration: databaseGeneration)
    else { return }

    do {
      for table in Table.allCases {
        var cursor: Int64 = 0
        while true {
          try Task.checkCancellation()
          do {
            guard let next = try pruneBatch(in: table, after: cursor) else { break }
            cursor = next
            try await Task.sleep(for: .milliseconds(1))
          } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
            try await Task.sleep(for: .milliseconds(50))
          }
        }
      }
      try Data(databaseGeneration.utf8).write(to: Self.markerURL(for: databaseURL), options: .atomic)
    } catch is CancellationError {
      // Committed batches remain deleted. The next launch scans for what remains.
    } catch {
      Logger(subsystem: "Ibudo", category: "Storage")
        .warning("File search cleanup deferred: \(String(describing: error), privacy: .private)")
    }
  }

  static func isComplete(databaseURL: URL, databaseGeneration: String) -> Bool {
    (try? String(contentsOf: markerURL(for: databaseURL), encoding: .utf8)) == databaseGeneration
  }

  private static func markerURL(for databaseURL: URL) -> URL {
    databaseURL.appendingPathExtension("file-search-backlog-v1")
  }

  enum Table: String, CaseIterable {
    case snapshots = "file_tree_index"
    case records = "search_records"

    var obsolete: String {
      switch self {
      case .snapshots:
        // A newer attempt supersedes an incomplete row. A completed row can
        // only be superseded by a newer completed row for the same root.
        """
        NOT EXISTS (
          SELECT 1 FROM session_workspace_tabs t
          WHERE t.id = old.workspace_tab_id AND t.workspace_id = old.workspace_id
        ) OR EXISTS (
          SELECT 1 FROM file_tree_index newer
          WHERE (newer.workspace_id, newer.workspace_tab_id, newer.root_path, newer.source_pane_content_id)
              = (old.workspace_id, old.workspace_tab_id, old.root_path, old.source_pane_content_id)
            AND (newer.updated_at, newer.root_generation, newer.index_generation, newer.content_revision)
              > (old.updated_at, old.root_generation, old.index_generation, old.content_revision)
            AND (old.status NOT IN ('ready', 'limited', 'stale')
              OR newer.status IN ('ready', 'limited', 'stale'))
        )
        """
      case .records:
        """
        NOT EXISTS (
          SELECT 1 FROM file_tree_index f
          WHERE (f.workspace_id, f.workspace_tab_id, f.root_path, f.source_pane_content_id,
                 f.root_generation, f.index_generation, f.content_revision)
              = (old.workspace_id, old.workspace_tab_id, old.root_path, old.source_pane_content_id,
                 old.root_generation, old.index_generation, old.content_revision)
        )
        """
      }
    }
  }

  func pruneBatch(in table: Table, after cursor: Int64, limit: Int = 64) throws -> Int64? {
    try database.queue.writeWithoutTransaction { db in
      // Keep a contention wait from monopolizing the shared queue.
      let busyTimeout = try Int.fetchOne(db, sql: "PRAGMA busy_timeout") ?? 0
      try db.execute(sql: "PRAGMA busy_timeout = 10")
      defer { try? db.execute(sql: "PRAGMA busy_timeout = \(busyTimeout)") }

      var next: Int64?
      try db.inTransaction(.immediate) {
        // Limit rows examined as well as deletions. LIMIT on matching rows
        // could scan millions of retained records inside one transaction.
        let rowIDs = try Int64.fetchAll(db, sql: """
          SELECT rowid FROM \(table.rawValue) WHERE rowid > ? ORDER BY rowid LIMIT ?
          """, arguments: [cursor, limit])
        guard let last = rowIDs.last else { return .commit }
        // Rows written since launch may belong to an in-flight rebuild.
        try db.execute(sql: """
          DELETE FROM \(table.rawValue) AS old
          WHERE rowid > ? AND rowid <= ? AND updated_at < ? AND (\(table.obsolete))
          """, arguments: [cursor, last, cutoff])
        next = last
        return .commit
      }
      return next
    }
  }
}
