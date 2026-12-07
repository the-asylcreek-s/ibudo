import Foundation
import GRDB
import IbudoCore
import OSLog

struct FileSearchMembership: Equatable, Sendable {
  let workspaceByTab: [String: String]
  let tabByPane: [String: String]

  init(_ rows: SessionRowSnapshot) {
    workspaceByTab = rows.workspaceTabs.reduce(into: [:]) { $0[$1.id] = $1.workspaceID }
    tabByPane = rows.paneTabs.reduce(into: [:]) { $0[$1.id] = $1.workspaceTabID }
  }

  func removals(from current: Self) -> [FileSearchSnapshotCleanup.Scope] {
    let removedTabs = workspaceByTab.compactMap { tab, workspace -> FileSearchSnapshotCleanup.Scope? in
      guard current.workspaceByTab[tab] != workspace else { return nil }
      return .removed(workspace: workspace, tab: tab, pane: nil)
    }
    let removedPanes = tabByPane.compactMap { pane, tab -> FileSearchSnapshotCleanup.Scope? in
      guard let workspace = workspaceByTab[tab], current.workspaceByTab[tab] == workspace,
        current.tabByPane[pane] != tab else { return nil }
      return .removed(workspace: workspace, tab: tab, pane: pane)
    }
    return removedTabs + removedPanes
  }

  func contains(workspace: String, tab: String, pane: String) -> Bool {
    workspaceByTab[tab] == workspace && tabByPane[pane] == tab
  }
}

public struct FileSearchSnapshotCleanup: Sendable {
  private let database: AppDatabase
  private let cutoff: String
  private let recordBatchLimit: Int

  public init(database: AppDatabase, startedBefore: Date) {
    self.init(database: database, startedBefore: startedBefore, recordBatchLimit: 2_048)
  }

  init(database: AppDatabase, startedBefore: Date, recordBatchLimit: Int) {
    self.database = database
    self.cutoff = ISO8601Timestamp.string(from: startedBefore)
    self.recordBatchLimit = recordBatchLimit
  }

  public func run(databaseURL: URL, databaseGeneration: String) async {
    // A live replacement can be pruned while the launch sweep is still draining old rows.
    async let backlog: Void = runOnce(databaseURL: databaseURL, databaseGeneration: databaseGeneration)
    for await scope in database.fileSearchCleanupRequests.stream {
      guard !Task.isCancelled else { return }
      do {
        let cleanup = Self(
          database: database, startedBefore: Date(), recordBatchLimit: recordBatchLimit)
        try await cleanup.sweep(scope: scope)
      } catch is CancellationError {
        return
      } catch {
        Self.logDeferred(error)
      }
    }
    await backlog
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
      // Amortize record-deletion commits while releasing the queue between bounded batches.
      // Measured on an idle Mac: 2,048 rows hold the shared queue about 50 ms per batch; 4,096 held it 380-570 ms.
      let limit = table == .records ? recordBatchLimit : 64
      var cursor: [DatabaseValue]?
      while true {
        try Task.checkCancellation()
        do {
          guard let next = try pruneBatch(in: table, after: cursor, limit: limit, scope: scope) else { break }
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
    case removed(workspace: String, tab: String, pane: String?)
    case root(FileSearchRootIdentity)

    var isRoot: Bool {
      if case .root = self { return true }
      return false
    }

    var filter: (sql: String, arguments: StatementArguments) {
      switch self {
      case .backlog:
        ("1", [])
      case .removed(let workspace, let tab, let pane):
        if let pane {
          ("old.workspace_id = ? AND old.workspace_tab_id = ? AND old.source_pane_content_id = ?",
           [workspace, tab, pane])
        } else {
          ("old.workspace_id = ? AND old.workspace_tab_id = ?", [workspace, tab])
        }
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

    func obsolete(in scope: Scope, hasMembership: Bool) -> String {
      switch self {
      case .snapshots:
        switch scope {
        case .removed:
          return Self.absentFromMembership
        case .backlog, .root:
          let sameGeneration = """
            newer.root_generation = old.root_generation
              AND \(Self.identity("newer")) > \(Self.identity("old"))
            """
          let otherGeneration = """
            newer.root_generation <> old.root_generation
              AND (newer.updated_at, newer.root_generation) > (old.updated_at, old.root_generation)
            """
          let order: String
          if case .root = scope {
            order = """
              (newer.root_generation, newer.index_generation, newer.content_revision) = (?, ?, ?)
              AND ((\(sameGeneration)) OR (\(otherGeneration)))
              AND \(Self.completed("newer"))
              """
          } else {
            // A lower identity with a late timestamp must not become the winner after its
            // generation's head is pruned in an earlier batch.
            order = """
              ((\(sameGeneration) AND (NOT \(Self.completed("old")) OR \(Self.completed("newer"))))
                OR (\(otherGeneration) AND \(Self.completed("newer"))
                  AND NOT \(Self.hasHigherCompletedIdentity(than: "newer"))
                  AND NOT EXISTS (
                    SELECT 1 FROM file_tree_index peer
                    WHERE \(Self.sameRoot("peer", "old"))
                      AND peer.root_generation = old.root_generation
                      AND \(Self.completed("peer"))
                      AND (peer.updated_at, peer.root_generation) > (newer.updated_at, newer.root_generation)
                  )))
              """
          }
          let superseded = """
            EXISTS (
              SELECT 1 FROM file_tree_index newer
              WHERE \(Self.sameRoot("newer", "old"))
                AND (\(order))
            )
            """
          if case .backlog = scope, hasMembership { return "\(Self.absentFromMembership) OR \(superseded)" }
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
            AND f.stale_reason IS NOT '\(FileSearchIndexStore.pendingRecordReplacement)'
        )
        """
      }
    }

    static func hasHigherCompletedIdentity(than candidate: String) -> String {
      """
      EXISTS (
        SELECT 1 FROM file_tree_index higher
        WHERE \(sameRoot("higher", candidate))
          AND higher.root_generation = \(candidate).root_generation
          AND \(identity("higher")) > \(identity(candidate))
          AND \(completed("higher"))
      )
      """
    }

    private static func sameRoot(_ lhs: String, _ rhs: String) -> String {
      let columns = ["workspace_id", "workspace_tab_id", "root_path", "source_pane_content_id"]
      return "\(tuple(lhs, columns)) = \(tuple(rhs, columns))"
    }

    private static func identity(_ alias: String) -> String {
      tuple(alias, FileSearchIndexStore.snapshotIdentityOrder)
    }

    private static func tuple(_ alias: String, _ columns: [String]) -> String {
      "(" + columns.map { "\(alias).\($0)" }.joined(separator: ", ") + ")"
    }

    private static func completed(_ alias: String) -> String {
      "\(alias).status IN ('ready', 'limited', 'stale')"
    }

    private static let absentFromMembership = """
      NOT file_search_member(old.workspace_id, old.workspace_tab_id, old.source_pane_content_id)
      """

  }

  private func batchSelection(
    in table: Table, after cursor: [DatabaseValue]?, limit: Int, scope: Scope
  ) -> (sql: String, arguments: StatementArguments) {
    let filter = scope.filter
    var arguments = filter.arguments
    let key: [String]
    switch scope {
    case .backlog:
      key = ["rowid"]
    case .removed:
      key = ["root_path", "source_pane_content_id", "root_generation", "index_generation", "content_revision"]
        + (table == .records ? ["id"] : [])
    case .root:
      // The generation index includes rowid, so record batches can follow table page order within a generation.
      key = ["root_generation", "index_generation", "content_revision"] + (table == .records ? ["rowid"] : [])
    }

    // Match the scope index's order so SQLite can stop at LIMIT without sorting the scope.
    let columns = key.joined(separator: ", ")
    // Older orphaned records of this root may still be draining in the launch sweep.
    let newestFirst = table == .records && scope.isRoot
    let order = newestFirst ? key.map { "\($0) DESC" }.joined(separator: ", ") : columns
    let comparison = newestFirst ? "<" : ">"
    var predicate = filter.sql
    if let cursor {
      let placeholders = key.map { _ in "?" }.joined(separator: ", ")
      predicate += " AND (\(columns)) \(comparison) (\(placeholders))"
      arguments += StatementArguments(cursor)
    }
    arguments += [limit]
    return (
      "SELECT rowid, \(columns) FROM \(table.rawValue) AS old WHERE \(predicate) ORDER BY \(order) LIMIT ?",
      arguments
    )
  }

  func pruneBatch(
    in table: Table, after cursor: [DatabaseValue]? = nil, limit: Int = 64, scope: Scope = .backlog
  ) throws -> [DatabaseValue]? {
    let selection = batchSelection(in: table, after: cursor, limit: limit, scope: scope)
    return try database.queue.writeWithoutTransaction { db in
      let membership = database.fileSearchMembership.withLock { $0 }
      if case .removed = scope, membership == nil { return nil }

      let membershipFunction: DatabaseFunction?
      if table == .snapshots, !scope.isRoot, let membership {
        let function = DatabaseFunction("file_search_member", argumentCount: 3, pure: true) { values in
          guard let workspace = String.fromDatabaseValue(values[0]),
            let tab = String.fromDatabaseValue(values[1]),
            let pane = String.fromDatabaseValue(values[2]) else { return true }
          return membership.contains(workspace: workspace, tab: tab, pane: pane)
        }
        db.add(function: function)
        membershipFunction = function
      } else {
        membershipFunction = nil
      }
      defer {
        if let membershipFunction { db.remove(function: membershipFunction) }
      }

      // Keep a contention wait from monopolizing the shared queue.
      let busyTimeout = try Int.fetchOne(db, sql: "PRAGMA busy_timeout") ?? 0
      try db.execute(sql: "PRAGMA busy_timeout = 10")
      defer { try? db.execute(sql: "PRAGMA busy_timeout = \(busyTimeout)") }

      var next: [DatabaseValue]?
      try db.inTransaction(.immediate) {
        let rows = try Row.fetchAll(db.cachedStatement(sql: selection.sql), arguments: selection.arguments)
        guard let last = rows.last else { return .commit }

        // Delete only the selected rowids. Newer rows may belong to an in-flight rebuild.
        let placeholders = rows.map { _ in "?" }.joined(separator: ", ")
        var arguments = StatementArguments(rows.map { $0[0] as Int64 })
        arguments += [cutoff]
        if table == .snapshots, case .root(let root) = scope {
          arguments += [root.rootGeneration.rawValue, root.indexGeneration.rawValue,
                        root.contentRevision.rawValue]
        }
        let deleteSQL = """
          DELETE FROM \(table.rawValue) AS old
          WHERE rowid IN (\(placeholders)) AND updated_at < ? AND (\(table.obsolete(in: scope, hasMembership: membership != nil)))
          """
        // Only cache the fixed-size DELETE. Final batches have varying placeholder counts.
        let statement = try rows.count == limit
          ? db.cachedStatement(sql: deleteSQL) : db.makeStatement(sql: deleteSQL)
        try statement.execute(arguments: arguments)
        next = (1..<last.count).map { last[$0] as DatabaseValue }
        return .commit
      }
      return next
    }
  }
}
