import Foundation
import GRDB
import IbudoCore

public struct FileSearchStoredSnapshot: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let status: FileSearchIndexStatus
  public let records: [FileSearchRecord]

  public init(
    root: FileSearchRootIdentity,
    status: FileSearchIndexStatus,
    records: [FileSearchRecord]
  ) {
    self.root = root
    self.status = status
    self.records = records
  }
}

public struct FileSearchStoredResult: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let status: FileSearchIndexStatus
  public let query: FileSearchQuery
  public let results: [FileSearchResult]

  public init(
    root: FileSearchRootIdentity,
    status: FileSearchIndexStatus,
    query: FileSearchQuery,
    results: [FileSearchResult]
  ) {
    self.root = root
    self.status = status
    self.query = query
    self.results = results
  }
}

public struct FileSearchStoredRecordReadMeasurement: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let rowCount: Int
  public let queryDurationMilliseconds: Double
  public let materializationDurationMilliseconds: Double

  public init(
    root: FileSearchRootIdentity,
    rowCount: Int,
    queryDurationMilliseconds: Double,
    materializationDurationMilliseconds: Double
  ) {
    self.root = root
    self.rowCount = rowCount
    self.queryDurationMilliseconds = queryDurationMilliseconds
    self.materializationDurationMilliseconds = materializationDurationMilliseconds
  }
}

public struct FileSearchIndexStore: Sendable {
  private let database: AppDatabase
  private let recordReadMeasurement: (@Sendable (FileSearchStoredRecordReadMeasurement) -> Void)?
  private static let rootIdentityWhereSQL = """
    workspace_id = ?
      AND workspace_tab_id = ?
      AND root_path = ?
      AND source_pane_content_id = ?
      AND root_generation = ?
      AND index_generation = ?
      AND content_revision = ?
    """
  private static let rootScopeWhereSQL = """
    workspace_id = ?
      AND workspace_tab_id = ?
      AND root_path = ?
      AND source_pane_content_id = ?
      AND root_generation = ?
    """

  private struct RecordSnapshot {
    var status: FileSearchIndexStatus
    var records: [FileSearchRecord]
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
    let storedStatus = StoredStatus(status)
    let timestamp = Self.timestampFormatter().string(from: Date())
    try database.queue.write { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
        return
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
            stale_reason = excluded.stale_reason,
            updated_at = excluded.updated_at
          """,
        arguments: rootStatusArguments(
          root: root,
          status: storedStatus,
          generation: generation,
          contentRevision: contentRevision,
          staleReason: nil,
          timestamp: timestamp
        )
      )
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
    let timestamp = Self.timestampFormatter().string(from: Date())
    try database.queue.write { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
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
    }
  }

  public func search(
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    limit: Int
  ) throws -> FileSearchStoredResult {
    let resultLimit = min(query.limit, FileSearchPolicy.clampedQueryLimit(limit))
    return try database.queue.read { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
        return FileSearchStoredResult(root: root, status: .idle, query: query, results: [])
      }
      let snapshot = try recordSnapshotForRoot(
        root,
        limit: FileSearchPolicy.defaultScannerRecordLimit,
        db: db
      )
      let records = snapshot.records
        .filter { record in
          (query.includeHidden || !record.isHidden)
            && (query.includeStaticNoise || !record.isStaticNoise)
        }
      let results =
        records
        .map {
          FileSearchResult(record: $0, score: FileSearchPolicy.score(record: $0, query: query))
        }
        .filter { query.normalizedText.isEmpty || $0.score > 0 }
        .sorted { lhs, rhs in
          if lhs.score != rhs.score {
            return lhs.score > rhs.score
          }
          if lhs.record.relativePath != rhs.record.relativePath {
            return lhs.record.relativePath < rhs.record.relativePath
          }
          return lhs.record.id.rawValue < rhs.record.id.rawValue
        }
        .prefix(resultLimit)

      return FileSearchStoredResult(
        root: root,
        status: snapshot.status,
        query: query,
        results: Array(results)
      )
    }
  }

  public func recordsForRoot(
    root: FileSearchRootIdentity,
    limit: Int
  ) throws -> FileSearchStoredSnapshot {
    try database.queue.read { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
        return FileSearchStoredSnapshot(root: root, status: .idle, records: [])
      }
      let snapshot = try recordSnapshotForRoot(root, limit: limit, db: db)
      return FileSearchStoredSnapshot(
        root: root, status: snapshot.status, records: snapshot.records)
    }
  }

  public func latestSnapshotForRootScope(
    rootContext: FileTreeRootContext,
    limit: Int
  ) throws -> FileSearchStoredSnapshot? {
    try database.queue.read { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
        return nil
      }
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT *
          FROM file_tree_index
          WHERE \(Self.rootScopeWhereSQL)
          ORDER BY index_generation DESC, content_revision DESC, updated_at DESC
          """,
        arguments: Self.rootScopeArguments(rootContext)
      )
      guard !rows.isEmpty else {
        return nil
      }
      let row = rows[0]
      let root = try Self.rootIdentity(from: row)
      return try FileSearchStoredSnapshot(
        root: root,
        status: Self.status(from: row),
        records: recordSnapshotForRoot(root, limit: limit, db: db).records
      )
    }
  }

  public func markStale(root: FileSearchRootIdentity, reason: String) throws {
    let timestamp = Self.timestampFormatter().string(from: Date())
    try database.queue.write { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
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
      let summary = try Self.summary(from: row)
      let staleStatus = StoredStatus(.stale(summary))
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
          try Self.encodeLimitReasons(summary.limitReasons),
          reason,
          timestamp,
        ] + Self.rootIdentityArguments(root)
      )
    }
  }

  public func clearRoot(root: FileSearchRootIdentity) throws {
    try database.queue.write { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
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
      guard try Self.hasRootIdentityColumns(db: db) else {
        return
      }
      try db.execute(
        sql: "DELETE FROM search_records WHERE \(Self.rootScopeWhereSQL)",
        arguments: Self.rootScopeArguments(root)
      )
      try db.execute(
        sql: "DELETE FROM file_tree_index WHERE \(Self.rootScopeWhereSQL)",
        arguments: Self.rootScopeArguments(root)
      )
    }
  }

  public func clearAllFileSearchRecords() throws {
    try database.queue.write { db in
      try db.execute(sql: "DELETE FROM search_records")
      try db.execute(sql: "DELETE FROM file_tree_index")
    }
  }

  public func summary(root: FileSearchRootIdentity?) throws -> FileSearchIndexSummary {
    try database.queue.read { db in
      guard try Self.hasRootIdentityColumns(db: db) else {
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
        return try Self.summary(from: row)
      }

      let rows = try Row.fetchAll(db, sql: "SELECT * FROM file_tree_index")
      return try rows.reduce(FileSearchIndexSummary()) { partial, row in
        let next = try Self.summary(from: row)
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

    return try Self.status(from: row)
  }

  private func recordSnapshotForRoot(
    _ root: FileSearchRootIdentity,
    limit: Int,
    db: Database
  ) throws -> RecordSnapshot {
    let exactStatus = try statusForExactRoot(root, db: db)
    let status = exactStatus ?? .idle
    guard limit > 0 else {
      return RecordSnapshot(status: status, records: [])
    }

    let exactRecords = try recordsForExactRoot(root, limit: limit, db: db)
    guard exactRecords.isEmpty else {
      return RecordSnapshot(status: status, records: exactRecords)
    }
    if Self.canUseRetainedRecords(status: status) {
      return RecordSnapshot(
        status: status,
        records: try retainedRecordsForRootScope(root, limit: limit, db: db)?.records ?? []
      )
    }
    if exactStatus == nil,
      let retained = try retainedRecordsForRootScope(root, limit: limit, db: db)
    {
      return RecordSnapshot(status: .stale(retained.summary), records: retained.records)
    }
    return RecordSnapshot(status: status, records: [])
  }

  private func recordsForExactRoot(
    _ root: FileSearchRootIdentity,
    limit: Int,
    db: Database
  ) throws -> [FileSearchRecord] {
    let timestampFormatter = Self.timestampFormatter()
    let clock = ContinuousClock()
    let queryStartedAt = clock.now
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT *
        FROM search_records
        WHERE \(Self.rootIdentityWhereSQL)
        ORDER BY relative_path COLLATE NOCASE ASC, id ASC
        LIMIT ?
        """,
      arguments: Self.rootIdentityArguments(root)
        + [min(limit, FileSearchPolicy.defaultScannerRecordLimit)]
    )
    let queryDuration = queryStartedAt.duration(to: clock.now)
    let materializationStartedAt = clock.now
    let records = try rows.map {
      try Self.record(
        from: $0,
        expectedRoot: root,
        timestampFormatter: timestampFormatter
      )
    }
    let materializationDuration = materializationStartedAt.duration(to: clock.now)
    recordReadMeasurement?(
      FileSearchStoredRecordReadMeasurement(
        root: root,
        rowCount: records.count,
        queryDurationMilliseconds: Self.milliseconds(queryDuration),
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
  ) throws -> (summary: FileSearchIndexSummary, records: [FileSearchRecord])? {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT *
        FROM file_tree_index
        WHERE \(Self.rootScopeWhereSQL)
        ORDER BY index_generation DESC, content_revision DESC, updated_at DESC
        """,
      arguments: Self.rootScopeArguments(root)
    )

    for row in rows {
      let candidateRoot = try Self.rootIdentity(from: row)
      guard candidateRoot != root else {
        continue
      }
      let records = try recordsForExactRoot(candidateRoot, limit: limit, db: db)
      if !records.isEmpty {
        return (try Self.summary(from: row), records)
      }
    }
    return nil
  }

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

  private static func hasRootIdentityColumns(db: Database) throws -> Bool {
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
    return requiredColumns.isSubset(of: columns)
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
    status: StoredStatus,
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
      (try? Self.encodeLimitReasons(status.summary.limitReasons)) ?? "[]",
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
    try db.execute(
      sql: """
        INSERT INTO search_records (
          id, root_path, workspace_id, workspace_tab_id, source_pane_content_id,
          root_generation, index_generation, content_revision, absolute_path,
          relative_path, basename, kind, byte_size, modification_date, is_hidden,
          is_static_noise, normalized_name, normalized_relative_path, updated_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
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
        record.modificationDate.map(Self.timestampFormatter().string(from:)),
        record.isHidden ? 1 : 0,
        record.isStaticNoise ? 1 : 0,
        record.normalizedName,
        record.normalizedRelativePath,
        timestamp,
      ]
    )
  }

  private static func record(
    from row: Row,
    expectedRoot: FileSearchRootIdentity,
    timestampFormatter: ISO8601DateFormatter
  ) throws -> FileSearchRecord {
    let id: String = row["id"]
    let rootPath: String = row["root_path"]
    let absolutePath: String = row["absolute_path"]
    let relativePath: String = row["relative_path"]
    let basename: String = row["basename"]
    let byteSize: Int? = row["byte_size"]
    let hidden: Int = row["is_hidden"]
    let staticNoise: Int = row["is_static_noise"]
    let normalizedName: String = row["normalized_name"]
    let normalizedRelativePath: String = row["normalized_relative_path"]
    let generation = FileSearchIndexGeneration(row["index_generation"])
    guard
      rootPath == expectedRoot.rootPath,
      generation == expectedRoot.indexGeneration,
      hidden == 0 || hidden == 1,
      staticNoise == 0 || staticNoise == 1
    else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH,
        message: "Invalid persisted search_records metadata"
      )
    }
    let modificationDate = try optionalDate(
      row["modification_date"],
      columnName: "modification_date",
      timestampFormatter: timestampFormatter
    )
    let kindRaw: String = row["kind"]
    guard let kind = FileTreeEntryKind(rawValue: kindRaw) else {
      throw DatabaseError(resultCode: .SQLITE_MISMATCH, message: "Invalid search_records.kind")
    }

    guard
      let record = FileSearchRecord(
        storedID: FileSearchRecordID(id),
        rootPath: rootPath,
        absolutePath: absolutePath,
        relativePath: relativePath,
        basename: basename,
        kind: kind,
        byteSize: byteSize,
        modificationDate: modificationDate,
        isHidden: hidden == 1,
        isStaticNoise: staticNoise == 1,
        normalizedName: normalizedName,
        normalizedRelativePath: normalizedRelativePath,
        generation: generation
      )
    else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH,
        message: "Invalid persisted search_records metadata"
      )
    }

    return record
  }

  private static func rootIdentity(from row: Row) throws -> FileSearchRootIdentity {
    try FileSearchRootIdentity(
      workspaceID: WorkspaceID(row["workspace_id"]),
      workspaceTabID: WorkspaceTabID(row["workspace_tab_id"]),
      rootPath: row["root_path"],
      sourcePaneContentID: PaneContentID(row["source_pane_content_id"]),
      rootGeneration: FileTreeContextGeneration(row["root_generation"]),
      indexGeneration: FileSearchIndexGeneration(row["index_generation"]),
      contentRevision: FileSearchContentRevision(row["content_revision"])
    )
  }

  private static func status(from row: Row) throws -> FileSearchIndexStatus {
    let summary = try summary(from: row)
    let kind: String = row["status"]

    switch kind {
    case "idle":
      return .idle
    case "queued":
      return .queued
    case "indexing":
      return .indexing(summary)
    case "ready":
      return .ready(summary)
    case "stale":
      return .stale(summary)
    case "limited":
      return .limited(summary)
    case "failed":
      let rawReason: String? = row["failure_reason"]
      let summaryPresent = (row["summary_present"] as Int? ?? 0) != 0
      return .failed(
        rawReason.flatMap(FileSearchFailureReason.init(rawValue:)) ?? .unknown,
        summaryPresent ? summary : nil
      )
    case "unavailable":
      let rawReason: String? = row["unavailable_reason"]
      return .unavailable(
        rawReason.flatMap(FileSearchUnavailableReason.init(rawValue:)) ?? .storageUnavailable)
    default:
      throw DatabaseError(resultCode: .SQLITE_MISMATCH, message: "Invalid file_tree_index.status")
    }
  }

  private static func summary(from row: Row) throws -> FileSearchIndexSummary {
    try FileSearchIndexSummary(
      indexedCount: row["indexed_count"],
      skippedCount: row["skipped_count"],
      limitedCount: row["limited_count"],
      maxDepthVisited: row["max_depth_visited"],
      elapsedMilliseconds: row["elapsed_milliseconds"],
      limitReasons: decodeLimitReasons(row["limit_reasons"])
    )
  }

  private static func encodeLimitReasons(_ reasons: Set<FileSearchLimitReason>) throws -> String {
    let rawReasons = reasons.map(\.rawValue).sorted()
    let data = try JSONEncoder().encode(rawReasons)
    return String(decoding: data, as: UTF8.self)
  }

  private static func decodeLimitReasons(_ value: String) throws -> Set<FileSearchLimitReason> {
    let data = Data(value.utf8)
    let rawReasons = try JSONDecoder().decode([String].self, from: data)
    return Set(rawReasons.compactMap(FileSearchLimitReason.init(rawValue:)))
  }

  private static func optionalDate(
    _ value: String?,
    columnName: String,
    timestampFormatter: ISO8601DateFormatter
  ) throws -> Date? {
    guard let value else {
      return nil
    }
    guard let date = timestampFormatter.date(from: value) else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH,
        message: "Invalid search_records.\(columnName) timestamp"
      )
    }
    return date
  }

  private static func timestampFormatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  private struct StoredStatus {
    let kind: String
    let failureReason: String?
    let unavailableReason: String?
    let summaryPresent: Bool
    let summary: FileSearchIndexSummary

    init(_ status: FileSearchIndexStatus) {
      switch status {
      case .idle:
        kind = "idle"
        failureReason = nil
        unavailableReason = nil
        summaryPresent = false
        summary = FileSearchIndexSummary()
      case .queued:
        kind = "queued"
        failureReason = nil
        unavailableReason = nil
        summaryPresent = false
        summary = FileSearchIndexSummary()
      case .indexing(let summary):
        kind = "indexing"
        failureReason = nil
        unavailableReason = nil
        summaryPresent = true
        self.summary = summary
      case .ready(let summary):
        kind = "ready"
        failureReason = nil
        unavailableReason = nil
        summaryPresent = true
        self.summary = summary
      case .stale(let summary):
        kind = "stale"
        failureReason = nil
        unavailableReason = nil
        summaryPresent = true
        self.summary = summary
      case .limited(let summary):
        kind = "limited"
        failureReason = nil
        unavailableReason = nil
        summaryPresent = true
        self.summary = summary
      case .failed(let reason, let summary):
        kind = "failed"
        failureReason = reason.rawValue
        unavailableReason = nil
        summaryPresent = summary != nil
        self.summary = summary ?? FileSearchIndexSummary()
      case .unavailable(let reason):
        kind = "unavailable"
        failureReason = nil
        unavailableReason = reason.rawValue
        summaryPresent = false
        summary = FileSearchIndexSummary()
      }
    }
  }
}
