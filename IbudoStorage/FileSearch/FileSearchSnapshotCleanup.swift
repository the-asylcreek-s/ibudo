import Foundation
import GRDB
import IbudoCore
import OSLog

public struct FileSearchSnapshotCleanup: Sendable {
  private let database: AppDatabase
  private let cutoff: String

  public init(database: AppDatabase, startedBefore: Date) {
    self.database = database
    self.cutoff = FileSearchIndexRowCodec.timestampFormatter().string(from: startedBefore)
  }

  public func run(databaseURL: URL, databaseGeneration: String) async {
    await runOnce(databaseURL: databaseURL, databaseGeneration: databaseGeneration)
    for await scope in database.fileSearchCleanupRequests.stream {
      guard !Task.isCancelled else { return }
      do {
        let cleanup = Self(database: database, startedBefore: Date())
        try await cleanup.sweep(scope: scope)
      } catch is CancellationError {
        return
      } catch {
        Self.logDeferred(error)
      }
    }
  }

  func runOnce(databaseURL: URL, databaseGeneration: String) async {
    do {
      // A launch sweep also recovers forward pruning interrupted by a quit or crash.
      try await sweep(scope: .backlog)
      try Task.checkCancellation()
      try Data(databaseGeneration.utf8).write(to: Self.markerURL(for: databaseURL), options: .atomic)
    } catch is CancellationError {
      // Committed batches remain deleted. The next launch scans for what remains.
    } catch {
      Self.logDeferred(error)
    }
  }

  private func sweep(scope: Scope) async throws {
    for table in Table.allCases {
      var cursor: Int64 = 0
      while true {
        try Task.checkCancellation()
        do {
          guard let next = try pruneBatch(in: table, after: cursor, scope: scope) else { break }
          cursor = next
          try await Task.sleep(for: .milliseconds(1))
        } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY {
          try await Task.sleep(for: .milliseconds(50))
        }
      }
    }
  }

  private static func logDeferred(_ error: Error) {
    Logger(subsystem: "Ibudo", category: "Storage")
      .warning("File search cleanup deferred: \(String(describing: error), privacy: .private)")
  }

  enum Scope: Sendable {
    case backlog
    case closedTab(workspace: String, tab: String)
    case root(FileSearchRootIdentity)

    var filter: (sql: String, arguments: StatementArguments) {
      switch self {
      case .backlog:
        ("1", [])
      case .closedTab(let workspace, let tab):
        ("old.workspace_id = ? AND old.workspace_tab_id = ?", [workspace, tab])
      case .root(let root):
        (
          """
          old.workspace_id = ? AND old.workspace_tab_id = ?
            AND old.root_path = ? AND old.source_pane_content_id = ?
          """,
          [root.workspaceID.rawValue, root.workspaceTabID.rawValue,
           root.rootPath, root.sourcePaneContentID.rawValue]
        )
      }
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

    func obsolete(in scope: Scope) -> String {
      switch self {
      case .snapshots:
        switch scope {
        case .closedTab:
          return Self.closedTab
        case .backlog, .root:
          let order: String
          if case .root = scope {
            order = """
              (newer.root_generation, newer.index_generation, newer.content_revision) = (?, ?, ?)
              AND (
                (newer.root_generation = old.root_generation
                  AND (newer.index_generation, newer.content_revision)
                    > (old.index_generation, old.content_revision))
                OR (newer.root_generation <> old.root_generation
                  AND (newer.updated_at, newer.root_generation) > (old.updated_at, old.root_generation))
              )
              AND newer.status IN ('ready', 'limited', 'stale')
              """
          } else {
            order = """
              (newer.updated_at, newer.root_generation, newer.index_generation, newer.content_revision)
                > (old.updated_at, old.root_generation, old.index_generation, old.content_revision)
              AND (old.status NOT IN ('ready', 'limited', 'stale')
                OR newer.status IN ('ready', 'limited', 'stale'))
              """
          }
          let superseded = """
            EXISTS (
              SELECT 1 FROM file_tree_index newer
              WHERE (newer.workspace_id, newer.workspace_tab_id, newer.root_path, newer.source_pane_content_id)
                  = (old.workspace_id, old.workspace_tab_id, old.root_path, old.source_pane_content_id)
                AND \(order)
            )
            """
          if case .backlog = scope { return "\(Self.closedTab) OR \(superseded)" }
          return superseded
        }
      case .records:
        return """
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

    private static let closedTab = """
      NOT EXISTS (
        SELECT 1 FROM session_workspace_tabs t
        WHERE t.id = old.workspace_tab_id AND t.workspace_id = old.workspace_id
      )
      """
  }

  func pruneBatch(
    in table: Table, after cursor: Int64, limit: Int = 64, scope: Scope = .backlog
  ) throws -> Int64? {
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
        // Rows written after the sweep began may belong to an in-flight rebuild.
        let filter = scope.filter
        var arguments: StatementArguments = [cursor, last, cutoff]
        arguments += filter.arguments
        if table == .snapshots, case .root(let root) = scope {
          arguments += [root.rootGeneration.rawValue, root.indexGeneration.rawValue,
                        root.contentRevision.rawValue]
        }
        // Force the bounded rowid range even when a scope matches another index.
        try db.execute(sql: """
          DELETE FROM \(table.rawValue) AS old NOT INDEXED
          WHERE rowid > ? AND rowid <= ? AND updated_at < ? AND (\(filter.sql)) AND (\(table.obsolete(in: scope)))
          """, arguments: arguments)
        next = last
        return .commit
      }
      return next
    }
  }
}
