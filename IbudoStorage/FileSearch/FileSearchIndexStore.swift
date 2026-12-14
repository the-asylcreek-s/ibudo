import Foundation
import GRDB
import IbudoCore
import os

public struct FileSearchIndexStore: Sendable {
  private let database: AppDatabase
  private let recordReadMeasurement: (@Sendable (FileSearchStoredRecordReadMeasurement) -> Void)?
  private let writtenRecords = WrittenRecordDigests()
  private static let rootIdentityWhereSQL = """
    workspace_id = ?
      AND workspace_tab_id = ?
      AND root_path = ?
      AND source_pane_content_id = ?
      AND root_generation = ?
      AND index_generation = ?
      AND content_revision = ?
    """
  private static let stableRootWhereSQL = """
    workspace_id = ?
      AND workspace_tab_id = ?
      AND root_path = ?
      AND source_pane_content_id = ?
    """
  static let pendingRecordReplacement = "pending_record_replacement"
  static let snapshotIdentityOrder = ["index_generation", "content_revision"]
  private static let snapshotOrderSQL = snapshotIdentityOrder.map { "\($0) DESC" }
    .joined(separator: ", ")

  private static let rootScopeWhereSQL = "\(stableRootWhereSQL) AND root_generation = ?"

  private static func crossGenerationOrder(_ row: Row) -> (String, Int) {
    (row["updated_at"], row["root_generation"])
  }

  private struct RecordSnapshot {
    var status: FileSearchIndexStatus
    var batch: RecordRows?
  }

  private struct RecordRows {
    var root: FileSearchRootIdentity
    var rows: [Row]
    var queryDuration: Duration
  }

  public init(
    database: AppDatabase,
    recordReadMeasurement: (@Sendable (FileSearchStoredRecordReadMeasurement) -> Void)? = nil
  ) {
    self.database = database
    self.recordReadMeasurement = recordReadMeasurement
  }

  public func upsertRootStatus(
    root: FileSearchRootIdentity,
    status: FileSearchIndexStatus,
    generation: FileSearchIndexGeneration,
    contentRevision: FileSearchContentRevision
  ) throws {
    try Self.validateRootIdentity(root, generation: generation, contentRevision: contentRevision)
    let storedStatus = FileSearchIndexRowCodec.StoredStatus(status)
    let timestamp = ISO8601Timestamp.string(from: Date())
    try database.queue.write { db in
      guard try hasRootIdentityColumns(db: db) else {
        return
      }
      // Reset can leave orphaned records for the same identity a rebuild is about to queue.
      var staleReason: String?
      if case .queued = status {
        let arguments = Self.rootIdentityArguments(root)
        if try Int.fetchOne(
          db,
          sql: """
            SELECT 1 FROM search_records WHERE \(Self.rootIdentityWhereSQL)
            AND NOT EXISTS (SELECT 1 FROM file_tree_index WHERE \(Self.rootIdentityWhereSQL))
            LIMIT 1
            """,
          arguments: arguments + arguments
        ) != nil {
          staleReason = Self.pendingRecordReplacement
        }
      }
      try db.execute(
        sql: """
          INSERT INTO file_tree_index (
            root_path, workspace_id, workspace_tab_id, source_pane_content_id,
            root_generation, index_generation, content_revision, status, failure_reason,
            unavailable_reason, summary_present, indexed_count, skipped_count, limited_count,
            max_depth_visited, elapsed_milliseconds, limit_reasons, stale_reason, updated_at
          )
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(
            workspace_id,
            workspace_tab_id,
            root_path,
            source_pane_content_id,
            root_generation,
            index_generation,
            content_revision
          ) DO UPDATE SET
            status = excluded.status,
            failure_reason = excluded.failure_reason,
            unavailable_reason = excluded.unavailable_reason,
            summary_present = excluded.summary_present,
            indexed_count = excluded.indexed_count,
            skipped_count = excluded.skipped_count,
            limited_count = excluded.limited_count,
            max_depth_visited = excluded.max_depth_visited,
            elapsed_milliseconds = excluded.elapsed_milliseconds,
            limit_reasons = excluded.limit_reasons,
            stale_reason = CASE
              WHEN file_tree_index.stale_reason = '\(Self.pendingRecordReplacement)'
              THEN file_tree_index.stale_reason
              ELSE excluded.stale_reason
            END,
            updated_at = excluded.updated_at
          """,
        arguments: rootStatusArguments(
          root: root,
          status: storedStatus,
          generation: generation,
          contentRevision: contentRevision,
          staleReason: staleReason,
          timestamp: timestamp
        )
      )
    }
    switch status {
    case .ready, .limited:
      database.fileSearchCleanupRequests.continuation.yield(.root(root))
    default:
      break
    }
  }

  public func replaceRecords(
    root: FileSearchRootIdentity,
    generation: FileSearchIndexGeneration,
    records: [FileSearchRecord]
  ) throws {
    try Self.validateRootIdentity(
      root,
      generation: generation,
      contentRevision: root.contentRevision
    )
    try records.forEach { try Self.validateRecord($0, root: root, generation: generation) }
    let written = WrittenRecordDigests.Key(root: root, generation: generation)
    let digest = WrittenRecordDigests.digest(records)
    if writtenRecords.digest(for: written) == digest,
      try keepUnchangedRecords(root: root, generation: generation, count: records.count)
    {
      return
    }
    let timestamp = ISO8601Timestamp.string(from: Date())
    try database.queue.write { db in
      guard try hasRootIdentityColumns(db: db) else {
        return
      }
      try db.execute(
        sql: "DELETE FROM search_records WHERE \(Self.rootIdentityWhereSQL)",
        arguments: Self.rootIdentityArguments(
          root,
          indexGeneration: generation,
          contentRevision: root.contentRevision
        )
      )

      for record in records {
        try insert(record: record, root: root, generation: generation, timestamp: timestamp, db: db)
      }
      try db.execute(
        sql: """
          UPDATE file_tree_index SET stale_reason = NULL
          WHERE \(Self.rootIdentityWhereSQL) AND stale_reason = ?
          """,
        arguments: Self.rootIdentityArguments(root) + [Self.pendingRecordReplacement]
      )
    }
    writtenRecords.record(digest, for: written)
  }

  /// Returning to a tab re-scans its root. Rewriting an unchanged index (50k rows for a home
  /// directory) held the shared database queue, and the main thread's session write, for ~0.5 s.
  /// The row count guards against rows deleted since this process wrote them.
  private func keepUnchangedRecords(
    root: FileSearchRootIdentity,
    generation: FileSearchIndexGeneration,
    count: Int
  ) throws -> Bool {
    try database.queue.write { db in
      guard try hasRootIdentityColumns(db: db) else {
        return false
      }
      let storedCount = try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM search_records WHERE \(Self.rootIdentityWhereSQL)",
        arguments: Self.rootIdentityArguments(
          root, indexGeneration: generation, contentRevision: root.contentRevision)
      )
      guard storedCount == count else {
        return false
      }
      try db.execute(
        sql: """
          UPDATE file_tree_index SET stale_reason = NULL
          WHERE \(Self.rootIdentityWhereSQL) AND stale_reason = ?
          """,
        arguments: Self.rootIdentityArguments(root) + [Self.pendingRecordReplacement]
      )
      return true
    }
  }

  public func search(
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    limit: Int
  ) throws -> FileSearchStoredResult {
    let resultLimit = min(query.limit, FileSearchPolicy.clampedQueryLimit(limit))
    let snapshot = try recordsForRoot(root: root, limit: FileSearchPolicy.defaultScannerRecordLimit)
    let records = snapshot.records.filter { record in
      (query.includeHidden || !record.isHidden)
        && (query.includeStaticNoise || !record.isStaticNoise)
    }
    let prepared = FileSearchPolicy.PreparedQuery(query)
    let results = records
      .map { FileSearchResult(record: $0, score: FileSearchPolicy.score(record: $0, prepared: prepared)) }
      .filter { query.normalizedText.isEmpty || $0.score > 0 }
      .sorted { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        if lhs.record.relativePath != rhs.record.relativePath {
          return lhs.record.relativePath < rhs.record.relativePath
        }
        return lhs.record.id.rawValue < rhs.record.id.rawValue
      }
      .prefix(resultLimit)
    return FileSearchStoredResult(
      root: root, status: snapshot.status, query: query, results: Array(results))
  }

  public func recordsForRoot(
    root: FileSearchRootIdentity,
    limit: Int
  ) throws -> FileSearchStoredSnapshot {
    let snapshot = try database.queue.read { db in
      guard try hasRootIdentityColumns(db: db) else {
        return RecordSnapshot(status: .idle, batch: nil)
      }
      return try recordSnapshotForRoot(root, limit: limit, db: db)
    }
    return try FileSearchStoredSnapshot(
      root: root, status: snapshot.status, records: materialize(snapshot.batch))
  }

  public func latestSnapshotForRootScope(
    rootContext: FileTreeRootContext,
    limit: Int
  ) throws -> FileSearchStoredSnapshot? {
    let stored: (FileSearchRootIdentity, RecordSnapshot)? = try database.queue.read { db in
      guard try hasRootIdentityColumns(db: db) else { return nil }
      let exact = try Row.fetchOne(
        db,
        sql: """
          SELECT *
          FROM file_tree_index
          WHERE \(Self.rootScopeWhereSQL)
          ORDER BY \(Self.snapshotOrderSQL)
          LIMIT 1
          """,
        arguments: Self.rootScopeArguments(rootContext)
      )
      // Root generations restart at 1, so an exact match can predate another completed cache.
      let other = try Row.fetchOne(
        db,
        sql: """
          SELECT candidate.*
          FROM file_tree_index candidate
          WHERE \(Self.stableRootWhereSQL) AND root_generation <> ? AND status IN ('ready', 'limited', 'stale')
            AND NOT \(FileSearchSnapshotCleanup.Table.hasHigherCompletedIdentity(than: "candidate"))
          ORDER BY updated_at DESC, root_generation DESC
          LIMIT 1
          """,
        arguments: [
          rootContext.workspaceID.rawValue, rootContext.workspaceTabID.rawValue,
          rootContext.rootPath, rootContext.sourcePaneContentID.rawValue,
          rootContext.contextGeneration.rawValue,
        ]
      )
      let row: Row?
      if let exact, let other {
        row = Self.crossGenerationOrder(other) > Self.crossGenerationOrder(exact) ? other : exact
      } else {
        row = other ?? exact
      }
      guard var row else { return nil }
      var root = try FileSearchIndexRowCodec.rootIdentity(from: row)
      if root.rootGeneration == rootContext.contextGeneration {
        let snapshot = try recordSnapshotForRoot(root, limit: limit, db: db)
        switch snapshot.status {
        case .queued, .indexing, .failed:
          if limit > 0,
            let completed = try Row.fetchOne(
              db,
              sql: """
                SELECT * FROM file_tree_index
                WHERE \(Self.rootScopeWhereSQL) AND status IN ('ready', 'limited', 'stale')
                ORDER BY \(Self.snapshotOrderSQL)
                LIMIT 1
                """,
              arguments: Self.rootScopeArguments(rootContext))
          {
            let candidates = [completed, other].compactMap { $0 }
              .sorted { Self.crossGenerationOrder($0) > Self.crossGenerationOrder($1) }
            for candidate in candidates {
              let previousRoot = try FileSearchIndexRowCodec.rootIdentity(from: candidate)
              let batch = snapshot.batch?.root == previousRoot
                ? snapshot.batch : try recordsForExactRoot(previousRoot, limit: limit, db: db)
              if let batch, !batch.rows.isEmpty {
                let summary = try FileSearchIndexRowCodec.summary(from: candidate)
                return (root, RecordSnapshot(status: .stale(summary), batch: batch))
              }
            }
          }
          guard snapshot.batch == nil, let other else { return (root, snapshot) }
          row = other
          root = try FileSearchIndexRowCodec.rootIdentity(from: other)
        default:
          return (root, snapshot)
        }
      }

      // Keep the active generation's newest identity when it exists so the rebuild replaces it.
      let activeRoot = try exact.map { try FileSearchIndexRowCodec.rootIdentity(from: $0) }
        ?? FileSearchRootIdentity(
          workspaceID: root.workspaceID,
          workspaceTabID: root.workspaceTabID,
          rootPath: root.rootPath,
          sourcePaneContentID: root.sourcePaneContentID,
          rootGeneration: rootContext.contextGeneration,
          indexGeneration: root.indexGeneration,
          contentRevision: root.contentRevision
        )
      let summary = try FileSearchIndexRowCodec.summary(from: row)
      let batch = limit > 0 ? try recordsForExactRoot(root, limit: limit, db: db) : nil
      return (activeRoot, RecordSnapshot(status: .stale(summary), batch: batch))
    }
    guard let (root, snapshot) = stored else { return nil }
    return try FileSearchStoredSnapshot(
      root: root, status: snapshot.status, records: materialize(snapshot.batch))
  }

  public func markStale(root: FileSearchRootIdentity, reason: String) throws {
    let timestamp = ISO8601Timestamp.string(from: Date())
    try database.queue.write { db in
      guard try hasRootIdentityColumns(db: db) else {
        return
      }
      guard
        let row = try Row.fetchOne(
          db,
          sql: "SELECT * FROM file_tree_index WHERE \(Self.rootIdentityWhereSQL)",
          arguments: Self.rootIdentityArguments(root)
        )
      else {
        return
      }
      let summary: FileSearchIndexSummary
      switch try FileSearchIndexRowCodec.status(from: row) {
      case .ready(let acceptedSummary), .limited(let acceptedSummary), .stale(let acceptedSummary):
        summary = acceptedSummary
      default:
        return
      }
      let staleStatus = FileSearchIndexRowCodec.StoredStatus(.stale(summary))
      try db.execute(
        sql: """
          UPDATE file_tree_index
          SET status = ?, failure_reason = NULL, unavailable_reason = NULL,
            summary_present = ?, indexed_count = ?, skipped_count = ?, limited_count = ?,
            max_depth_visited = ?, elapsed_milliseconds = ?, limit_reasons = ?,
            stale_reason = ?, updated_at = ?
          WHERE \(Self.rootIdentityWhereSQL)
          """,
        arguments: [
          staleStatus.kind,
          staleStatus.summaryPresent ? 1 : 0,
          summary.indexedCount,
          summary.skippedCount,
          summary.limitedCount,
          summary.maxDepthVisited,
          summary.elapsedMilliseconds,
          try FileSearchIndexRowCodec.encodeLimitReasons(summary.limitReasons),
          reason,
          timestamp,
        ] + Self.rootIdentityArguments(root)
      )
    }
  }

  public func clearRoot(root: FileSearchRootIdentity) throws {
    try database.queue.write { db in
      guard try hasRootIdentityColumns(db: db) else {
        return
      }
      try db.execute(
        sql: "DELETE FROM search_records WHERE \(Self.rootIdentityWhereSQL)",
        arguments: Self.rootIdentityArguments(root)
      )
      try db.execute(
        sql: "DELETE FROM file_tree_index WHERE \(Self.rootIdentityWhereSQL)",
        arguments: Self.rootIdentityArguments(root)
      )
    }
  }

  public func clearRootScope(root: FileSearchRootIdentity) throws {
    try database.queue.write { db in
      guard try hasRootIdentityColumns(db: db) else {
        return
      }
      let arguments: StatementArguments = [
        root.workspaceID.rawValue, root.workspaceTabID.rawValue,
        root.rootPath, root.sourcePaneContentID.rawValue,
      ]
      try db.execute(
        sql: "DELETE FROM file_tree_index WHERE \(Self.stableRootWhereSQL)",
        arguments: arguments
      )
    }
    database.fileSearchCleanupRequests.continuation.yield(.root(root))
  }

  public func clearAllFileSearchRecords() throws {
    try database.queue.write { db in
      try db.execute(sql: "DELETE FROM search_records")
      try db.execute(sql: "DELETE FROM file_tree_index")
    }
  }

  public func summary(root: FileSearchRootIdentity?) throws -> FileSearchIndexSummary {
    try database.queue.read { db in
      guard try hasRootIdentityColumns(db: db) else {
        return FileSearchIndexSummary()
      }
      if let root {
        guard
          let row = try Row.fetchOne(
            db,
            sql: "SELECT * FROM file_tree_index WHERE \(Self.rootIdentityWhereSQL)",
            arguments: Self.rootIdentityArguments(root)
          )
        else {
          return FileSearchIndexSummary()
        }
        return try FileSearchIndexRowCodec.summary(from: row)
      }

      let rows = try Row.fetchAll(db, sql: "SELECT * FROM file_tree_index")
      return try rows.reduce(FileSearchIndexSummary()) { partial, row in
        let next = try FileSearchIndexRowCodec.summary(from: row)
        return FileSearchIndexSummary(
          indexedCount: partial.indexedCount + next.indexedCount,
          skippedCount: partial.skippedCount + next.skippedCount,
          limitedCount: partial.limitedCount + next.limitedCount,
          maxDepthVisited: max(partial.maxDepthVisited, next.maxDepthVisited),
          elapsedMilliseconds: partial.elapsedMilliseconds + next.elapsedMilliseconds,
          limitReasons: partial.limitReasons.union(next.limitReasons)
        )
      }
    }
  }

  private func statusForRoot(_ root: FileSearchRootIdentity, db: Database) throws
    -> FileSearchIndexStatus
  {
    try statusForExactRoot(root, db: db) ?? .idle
  }

  private func statusForExactRoot(_ root: FileSearchRootIdentity, db: Database) throws
    -> FileSearchIndexStatus?
  {
    guard
      let row = try Row.fetchOne(
        db,
        sql: "SELECT * FROM file_tree_index WHERE \(Self.rootIdentityWhereSQL)",
        arguments: Self.rootIdentityArguments(root)
      )
    else {
      return nil
    }

    return try FileSearchIndexRowCodec.status(from: row)
  }

  private func recordSnapshotForRoot(
    _ root: FileSearchRootIdentity,
    limit: Int,
    db: Database
  ) throws -> RecordSnapshot {
    let exactStatus = try statusForExactRoot(root, db: db)
    let status = exactStatus ?? .idle
    guard limit > 0 else {
      return RecordSnapshot(status: status, batch: nil)
    }

    let exactRecords = try recordsForExactRoot(root, limit: limit, db: db)
    if !exactRecords.rows.isEmpty {
      return RecordSnapshot(status: status, batch: exactRecords)
    }
    if Self.canUseRetainedRecords(status: status) {
      return RecordSnapshot(
        status: status,
        batch: try retainedRecordsForRootScope(root, limit: limit, db: db)?.batch
      )
    }
    if exactStatus == nil,
      let retained = try retainedRecordsForRootScope(root, limit: limit, db: db)
    {
      return RecordSnapshot(status: .stale(retained.summary), batch: retained.batch)
    }
    return RecordSnapshot(status: status, batch: nil)
  }

  private func recordsForExactRoot(
    _ root: FileSearchRootIdentity,
    limit: Int,
    db: Database
  ) throws -> RecordRows {
    let clock = ContinuousClock()
    let queryStartedAt = clock.now
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT *
        FROM search_records
        WHERE \(Self.rootIdentityWhereSQL)
          AND EXISTS (
            SELECT 1 FROM file_tree_index
            WHERE \(Self.rootIdentityWhereSQL) AND stale_reason IS NOT ?
          )
        ORDER BY relative_path COLLATE NOCASE ASC, id ASC
        LIMIT ?
        """,
      arguments: Self.rootIdentityArguments(root) + Self.rootIdentityArguments(root)
        + [Self.pendingRecordReplacement, min(limit, FileSearchPolicy.defaultScannerRecordLimit)]
    )
    let queryDuration = queryStartedAt.duration(to: clock.now)
    return RecordRows(root: root, rows: rows, queryDuration: queryDuration)
  }

  // Decoding and scoring large caches must not hold the queue used by UI session saves.
  private func materialize(_ batch: RecordRows?) throws -> [FileSearchRecord] {
    guard let batch else { return [] }
    let clock = ContinuousClock()
    let timestampFormatter = FileSearchIndexRowCodec.timestampFormatter()
    let materializationStartedAt = clock.now
    let records = try batch.rows.map {
      try FileSearchIndexRowCodec.record(
        from: $0,
        expectedRoot: batch.root,
        timestampFormatter: timestampFormatter
      )
    }
    let materializationDuration = materializationStartedAt.duration(to: clock.now)
    recordReadMeasurement?(
      FileSearchStoredRecordReadMeasurement(
        root: batch.root,
        rowCount: records.count,
        queryDurationMilliseconds: Self.milliseconds(batch.queryDuration),
        materializationDurationMilliseconds: Self.milliseconds(materializationDuration)
      )
    )
    return records
  }

  private static func milliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000
      + Double(components.attoseconds) / 1_000_000_000_000_000
  }

  private func retainedRecordsForRootScope(
    _ root: FileSearchRootIdentity,
    limit: Int,
    db: Database
  ) throws -> (summary: FileSearchIndexSummary, batch: RecordRows?)? {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT *
        FROM file_tree_index
        WHERE \(Self.rootScopeWhereSQL)
        ORDER BY \(Self.snapshotOrderSQL)
        """,
      arguments: Self.rootScopeArguments(root)
    )

    for row in rows {
      let candidateRoot = try FileSearchIndexRowCodec.rootIdentity(from: row)
      let records =
        candidateRoot == root ? nil : try recordsForExactRoot(candidateRoot, limit: limit, db: db)
      if records?.rows.isEmpty != false {
        switch try FileSearchIndexRowCodec.status(from: row) {
        case .ready, .limited, .stale:
          break
        default:
          continue
        }
      }
      return (try FileSearchIndexRowCodec.summary(from: row), records)
    }
    return nil
  }
}

extension FileSearchIndexStore {
  private static func rootIdentityArguments(
    _ root: FileSearchRootIdentity,
    indexGeneration: FileSearchIndexGeneration? = nil,
    contentRevision: FileSearchContentRevision? = nil
  ) -> StatementArguments {
    [
      root.workspaceID.rawValue,
      root.workspaceTabID.rawValue,
      root.rootPath,
      root.sourcePaneContentID.rawValue,
      root.rootGeneration.rawValue,
      (indexGeneration ?? root.indexGeneration).rawValue,
      (contentRevision ?? root.contentRevision).rawValue,
    ]
  }

  private static func rootScopeArguments(_ rootContext: FileTreeRootContext) -> StatementArguments {
    [
      rootContext.workspaceID.rawValue,
      rootContext.workspaceTabID.rawValue,
      rootContext.rootPath,
      rootContext.sourcePaneContentID.rawValue,
      rootContext.contextGeneration.rawValue,
    ]
  }

  private static func rootScopeArguments(_ root: FileSearchRootIdentity) -> StatementArguments {
    [
      root.workspaceID.rawValue,
      root.workspaceTabID.rawValue,
      root.rootPath,
      root.sourcePaneContentID.rawValue,
      root.rootGeneration.rawValue,
    ]
  }

  private func hasRootIdentityColumns(db: Database) throws -> Bool {
    if database.hasFileSearchRootIdentityColumns.withLock({ $0 }) {
      return true
    }
    let requiredColumns: Set<String> = [
      "workspace_id",
      "workspace_tab_id",
      "source_pane_content_id",
      "root_generation",
      "index_generation",
      "content_revision",
    ]
    let rows = try Row.fetchAll(db, sql: "PRAGMA table_info(file_tree_index)")
    let columns = Set(rows.map { row in row["name"] as String })
    let hasColumns = requiredColumns.isSubset(of: columns)
    if hasColumns {
      database.hasFileSearchRootIdentityColumns.withLock { $0 = true }
    }
    return hasColumns
  }

  private static func canUseRetainedRecords(status: FileSearchIndexStatus) -> Bool {
    switch status {
    case .queued, .indexing, .stale, .failed:
      return true
    default:
      return false
    }
  }

  private func rootStatusArguments(
    root: FileSearchRootIdentity,
    status: FileSearchIndexRowCodec.StoredStatus,
    generation: FileSearchIndexGeneration,
    contentRevision: FileSearchContentRevision,
    staleReason: String?,
    timestamp: String
  ) -> StatementArguments {
    [
      root.rootPath,
      root.workspaceID.rawValue,
      root.workspaceTabID.rawValue,
      root.sourcePaneContentID.rawValue,
      root.rootGeneration.rawValue,
      generation.rawValue,
      contentRevision.rawValue,
      status.kind,
      status.failureReason,
      status.unavailableReason,
      status.summaryPresent ? 1 : 0,
      status.summary.indexedCount,
      status.summary.skippedCount,
      status.summary.limitedCount,
      status.summary.maxDepthVisited,
      status.summary.elapsedMilliseconds,
      (try? FileSearchIndexRowCodec.encodeLimitReasons(status.summary.limitReasons)) ?? "[]",
      staleReason,
      timestamp,
    ]
  }

  private static func validateRootIdentity(
    _ root: FileSearchRootIdentity,
    generation: FileSearchIndexGeneration,
    contentRevision: FileSearchContentRevision
  ) throws {
    guard generation == root.indexGeneration else {
      throw DatabaseError(
        resultCode: .SQLITE_CONSTRAINT,
        message: "File search generation does not match root identity"
      )
    }
    guard contentRevision == root.contentRevision else {
      throw DatabaseError(
        resultCode: .SQLITE_CONSTRAINT,
        message: "File search content revision does not match root identity"
      )
    }
  }

  private static func validateRecord(
    _ record: FileSearchRecord,
    root: FileSearchRootIdentity,
    generation: FileSearchIndexGeneration
  ) throws {
    guard record.rootPath == root.rootPath else {
      throw DatabaseError(
        resultCode: .SQLITE_CONSTRAINT,
        message: "File search record root does not match root identity"
      )
    }
    guard record.generation == generation else {
      throw DatabaseError(
        resultCode: .SQLITE_CONSTRAINT,
        message: "File search record generation does not match replacement generation"
      )
    }
  }

  private func insert(
    record: FileSearchRecord,
    root: FileSearchRootIdentity,
    generation: FileSearchIndexGeneration,
    timestamp: String,
    db: Database
  ) throws {
    // Cached: a rebuild inserts every file of the root inside one write transaction.
    try db.cachedStatement(
      sql: """
        INSERT INTO search_records (
          id, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
          root_generation, index_generation, content_revision, absolute_path,
          relative_path, basename, kind, byte_size, modification_date, is_hidden,
          is_static_noise, normalized_name, normalized_relative_path, updated_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
    ).execute(
      arguments: [
        record.id.rawValue,
        root.rootPath,
        root.workspaceID.rawValue,
        root.workspaceTabID.rawValue,
        root.sourcePaneContentID.rawValue,
        root.rootGeneration.rawValue,
        generation.rawValue,
        root.contentRevision.rawValue,
        record.absolutePath,
        record.relativePath,
        record.basename,
        record.kind.rawValue,
        record.byteSize,
        record.modificationDate.map(ISO8601Timestamp.string(from:)),
        record.isHidden ? 1 : 0,
        record.isStaticNoise ? 1 : 0,
        record.normalizedName,
        record.normalizedRelativePath,
        timestamp,
      ]
    )
  }

}

/// Digests of the record sets this process last wrote, per root identity.
private final class WrittenRecordDigests: Sendable {
  struct Key: Hashable {
    var root: FileSearchRootIdentity
    var generation: FileSearchIndexGeneration
  }

  private let digests = OSAllocatedUnfairLock<[Key: Int]>(initialState: [:])

  static func digest(_ records: [FileSearchRecord]) -> Int {
    var hasher = Hasher()
    hasher.combine(records)
    return hasher.finalize()
  }

  func digest(for key: Key) -> Int? {
    digests.withLock { $0[key] }
  }

  func record(_ digest: Int, for key: Key) {
    digests.withLock { $0[key] = digest }
  }
}
