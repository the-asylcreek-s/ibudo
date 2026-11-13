import Foundation
import GRDB
import IbudoCore

public enum ActivityEventStoreReclassificationError: Error, Equatable, Sendable {
  case missingEvent
  case notGitHubEvent
  case categoryMismatch
  case foreignProducer
}

public struct ActivityEventReclassification: Equatable, Sendable {
  public let eventID: String
  public let expectedCategory: ActivityEventCategory
  public let eventType: String
  public let severity: ActivityEventSeverity
  public let status: ActivityEventStatus
  public let summary: String
  public let diagnosticCode: String?
  public let metadata: [String: ActivityMetadataValue]
  public let message: String?
  public let recovery: RecoveryKind?
  public let durationMS: Int?

  public init(
    eventID: String, expectedCategory: ActivityEventCategory, eventType: String,
    severity: ActivityEventSeverity, status: ActivityEventStatus, summary: String,
    diagnosticCode: String? = nil, metadata: [String: ActivityMetadataValue] = [:],
    message: String? = nil, recovery: RecoveryKind? = nil, durationMS: Int? = nil
  ) {
    self.eventID = eventID
    self.expectedCategory = expectedCategory
    self.eventType = eventType
    self.severity = severity
    self.status = status
    self.summary = summary
    self.diagnosticCode = diagnosticCode
    self.metadata = metadata
    self.message = message
    self.recovery = recovery
    self.durationMS = durationMS
  }
}

public struct GitHubActivityEventReclassification: Equatable, Sendable {
  public let eventID: String
  public let eventType: String
  public let severity: ActivityEventSeverity
  public let status: ActivityEventStatus
  public let summary: String
  public let diagnosticCode: String?
  public let metadata: [String: ActivityMetadataValue]

  public init(
    eventID: String, eventType: String, severity: ActivityEventSeverity,
    status: ActivityEventStatus, summary: String, diagnosticCode: String? = nil,
    metadata: [String: ActivityMetadataValue] = [:]
  ) {
    self.eventID = eventID
    self.eventType = eventType
    self.severity = severity
    self.status = status
    self.summary = summary
    self.diagnosticCode = diagnosticCode
    self.metadata = metadata
  }
}

public struct ActivityEventStore: Sendable {
  private let database: AppDatabase
  private let redactor: ActivityEventRedactor
  private static let producerInstance = UUID().uuidString
  private static let producerKeys: Set<String> = [
    "producer_kind", "producer_instance", "owning_server", "epoch",
  ]
  private static let insertActivityEventSQL = """
    INSERT INTO activity_events (
      id,
      occurred_at,
      category,
      event_type,
      severity,
      status,
      summary,
      message,
      action_id,
      diagnostic_code,
      recovery,
      duration_ms,
      attention_state,
      workspace_id,
      workspace_tab_id,
      pane_id,
      pane_index_at_creation,
      pane_kind,
      pane_title,
      cwd,
      repo_path,
      host_alias,
      remote_context,
      scope_type,
      scope_id,
      metadata,
      trace_id,
      span_id
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """

  public init(database: AppDatabase, redactor: ActivityEventRedactor = ActivityEventRedactor()) {
    self.database = database
    self.redactor = redactor
  }

  public func append(_ draft: ActivityEventDraft) throws -> ActivityEventRecord {
    guard let record = try append([draft]).first else {
      throw DatabaseError(
        resultCode: .SQLITE_MISUSE,
        message: "No activity event record was inserted"
      )
    }
    return record
  }

  public func append(_ drafts: [ActivityEventDraft]) throws -> [ActivityEventRecord] {
    let sanitizedDrafts = try sanitizeDrafts(drafts)
    guard !sanitizedDrafts.isEmpty else {
      return []
    }

    let now = Date()
    return try database.queue.write { db in
      try append(drafts: sanitizedDrafts, into: db)

      let resultIDs = sanitizedDrafts.map(\.id)
      _ = try Self.prune(now: now, policy: .default, in: db)

      return try fetchSurvivorRecords(for: resultIDs, in: db)
    }
  }

  public func reclassify(_ update: GitHubActivityEventReclassification) throws
    -> ActivityEventRecord
  {
    do {
      return try reclassify(
        ActivityEventReclassification(
          eventID: update.eventID, expectedCategory: .github,
          eventType: update.eventType, severity: update.severity, status: update.status,
          summary: update.summary, diagnosticCode: update.diagnosticCode,
          metadata: update.metadata))
    } catch ActivityEventStoreReclassificationError.categoryMismatch {
      throw ActivityEventStoreReclassificationError.notGitHubEvent
    }
  }

  public func reclassify(_ update: ActivityEventReclassification) throws
    -> ActivityEventRecord
  {
    try database.queue.write { db in
      guard
        let row = try Row.fetchOne(
          db, sql: "SELECT * FROM activity_events WHERE id = ?", arguments: [update.eventID])
      else {
        throw ActivityEventStoreReclassificationError.missingEvent
      }
      let existing = try Self.record(from: row).draft
      guard existing.category == update.expectedCategory else {
        throw ActivityEventStoreReclassificationError.categoryMismatch
      }
      guard existing.metadata["producer_kind"] != .string("server") else {
        throw ActivityEventStoreReclassificationError.foreignProducer
      }
      var metadata = update.metadata.filter { !Self.producerKeys.contains($0.key) }
      metadata.merge(existing.metadata.filter { Self.producerKeys.contains($0.key) }) { _, old in
        old
      }
      let draft = try redactor.sanitize(
        ActivityEventDraft(
          id: existing.id, occurredAt: existing.occurredAt,
          category: update.expectedCategory,
          eventType: update.eventType, severity: update.severity, status: update.status,
          summary: update.summary, message: update.message ?? existing.message,
          actionID: existing.actionID,
          diagnosticCode: update.diagnosticCode, recovery: update.recovery ?? existing.recovery,
          durationMS: update.durationMS ?? existing.durationMS,
          attentionState: existing.attentionState,
          context: existing.context, metadata: metadata, traceID: existing.traceID,
          spanID: existing.spanID))
      try db.execute(
        sql: """
          UPDATE activity_events
          SET event_type = ?, severity = ?, status = ?, summary = ?, diagnostic_code = ?,
              metadata = ?, message = ?, recovery = ?, duration_ms = ?
          WHERE id = ? AND category = ?
          """,
        arguments: [
          draft.eventType, draft.severity.rawValue, draft.status.rawValue, draft.summary,
          draft.diagnosticCode,
          serializeMetadata(
            draft.metadata.merging(
              existing.metadata.filter { Self.producerKeys.contains($0.key) }
            ) { _, existing in existing }), draft.message, draft.recovery?.rawValue,
          draft.durationMS, draft.id,
          update.expectedCategory.rawValue,
        ])
      return try Self.record(from: fetchRow(by: draft.id, in: db))
    }
  }

  private func sanitizeDrafts(_ drafts: [ActivityEventDraft]) throws -> [ActivityEventDraft] {
    try drafts.map { draft in
      let sanitized = try redactor.sanitize(draft)
      var metadata = sanitized.metadata.filter { !Self.producerKeys.contains($0.key) }
      metadata["producer_kind"] = .string("client")
      metadata["producer_instance"] = .string(Self.producerInstance)
      return ActivityEventDraft(
        id: sanitized.id, occurredAt: sanitized.occurredAt, category: sanitized.category,
        eventType: sanitized.eventType, severity: sanitized.severity, status: sanitized.status,
        summary: sanitized.summary, message: sanitized.message, actionID: sanitized.actionID,
        diagnosticCode: sanitized.diagnosticCode, recovery: sanitized.recovery,
        durationMS: sanitized.durationMS, attentionState: sanitized.attentionState,
        context: sanitized.context, metadata: metadata,
        traceID: sanitized.traceID, spanID: sanitized.spanID)
    }
  }

  private func append(drafts: [ActivityEventDraft], into db: Database) throws {
    for draft in drafts {
      try append(draft: draft, into: db)
    }
  }

  private func append(draft: ActivityEventDraft, into db: Database) throws {
    try db.execute(
      sql: Self.insertActivityEventSQL,
      arguments: appendArguments(for: draft)
    )
  }

  private func appendArguments(for draft: ActivityEventDraft) -> StatementArguments {
    [
      draft.id,
      Self.timestampFormatter().string(from: draft.occurredAt),
      draft.category.rawValue,
      draft.eventType,
      draft.severity.rawValue,
      draft.status.rawValue,
      draft.summary,
      draft.message,
      draft.actionID?.rawValue,
      draft.diagnosticCode,
      draft.recovery?.rawValue,
      draft.durationMS,
      draft.attentionState.rawValue,
      draft.context.workspaceID?.rawValue,
      draft.context.workspaceTabID?.rawValue,
      draft.context.paneID?.rawValue,
      draft.context.paneIndexAtCreation,
      draft.context.paneKind?.rawValue,
      draft.context.paneTitle,
      draft.context.cwd,
      draft.context.repoPath,
      draft.context.hostAlias,
      draft.context.remoteContext,
      draft.context.scopeType?.rawValue,
      draft.context.scopeID,
      serializeMetadata(draft.metadata),
      draft.traceID,
      draft.spanID,
    ]
  }

  private func fetchSurvivorRecords(for ids: [String], in db: Database) throws
    -> [ActivityEventRecord]
  {
    try ids.compactMap { id in
      guard
        let row = try Row.fetchOne(
          db, sql: "SELECT * FROM activity_events WHERE id = ?", arguments: [id])
      else {
        return nil
      }
      return try Self.record(from: row)
    }
  }

  public func event(id: String) throws -> ActivityEventRecord? {
    try database.queue.read { db in
      try Row.fetchOne(db, sql: "SELECT * FROM activity_events WHERE id = ?", arguments: [id])
        .map { try Self.record(from: $0) }
    }
  }

  public func recent(limit: Int, filter: ActivityEventFilter = ActivityEventFilter()) throws
    -> [ActivityEventRecord]
  {
    guard limit > 0 else {
      return []
    }

    return try database.queue.read { db in
      try Self.recent(in: db, limit: limit, filter: filter)
    }
  }

  /// Internal sidebar history. Expanding the prefix keeps live updates and older rows consistent.
  public func observeHistory(limit: Int, includingEventID: String? = nil) -> AsyncValueObservation<
    [ActivityEventRecord]
  > {
    ValueObservation.tracking { db in
      var records = try Self.recent(in: db, limit: max(1, limit), filter: ActivityEventFilter())
      if let id = includingEventID, !records.contains(where: { $0.draft.id == id }),
        let row = try Row.fetchOne(
          db, sql: "SELECT * FROM activity_events WHERE id = ?", arguments: [id])
      {
        records.append(try Self.record(from: row))
      }
      return records
    }.removeDuplicates().values(in: database.queue, bufferingPolicy: .bufferingNewest(1))
  }

  public func failedDiagnostics() async throws -> [FailedActivityDiagnosticsReport] {
    try await database.queue.read { db in
      try Self.recent(
        in: db, limit: FailedActivityDiagnosticsReport.maximumCount,
        filter: ActivityEventFilter(status: .failed)
      ).map(FailedActivityDiagnosticsReport.init(event:))
    }
  }

  private static func recent(in db: Database, limit: Int, filter: ActivityEventFilter) throws
    -> [ActivityEventRecord]
  {
    let filtered = FilterQuery(filter: filter)
    return try Row.fetchAll(
      db,
      sql: """
        SELECT * FROM activity_events
        \(filtered.whereSQL)
        ORDER BY occurred_at DESC, id DESC
        LIMIT ?
        """,
      arguments: StatementArguments(filtered.values + ["\(limit)"])
    ).map(Self.record(from:))
  }

  public func count(filter: ActivityEventFilter = ActivityEventFilter()) throws -> Int {
    try database.queue.read { db in
      let filtered = FilterQuery(filter: filter)
      return try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM activity_events\(filtered.whereSQL)",
        arguments: StatementArguments(filtered.values)
      ) ?? 0
    }
  }

  public func prune(now: Date, policy: ActivityRetentionPolicy = .default) throws
    -> ActivityRetentionResult
  {
    try database.queue.write { db in
      try Self.prune(now: now, policy: policy, in: db)
    }
  }

  private static func prune(now: Date, policy: ActivityRetentionPolicy, in db: Database) throws
    -> ActivityRetentionResult
  {
    let maxEvents = max(policy.maxEvents, 0)
    let maxAgeDays = max(policy.maxAgeDays, 0)
    let ageLimit = now.addingTimeInterval(-Double(maxAgeDays) * 86_400)

    try db.execute(
      sql: "DELETE FROM activity_events WHERE occurred_at < ?",
      arguments: [timestampFormatter().string(from: ageLimit)]
    )
    let prunedByAge = try Int.fetchOne(db, sql: "SELECT changes()") ?? 0

    if maxEvents == 0 {
      try db.execute(sql: "DELETE FROM activity_events")
      return ActivityRetentionResult(
        prunedByAge: prunedByAge,
        prunedByCount: try Int.fetchOne(db, sql: "SELECT changes()") ?? 0
      )
    }

    let keptIDs = try String.fetchAll(
      db,
      sql: """
        SELECT id FROM activity_events
        ORDER BY occurred_at DESC, id DESC
        LIMIT ?
        """,
      arguments: [maxEvents]
    )

    guard !keptIDs.isEmpty else {
      return ActivityRetentionResult(prunedByAge: prunedByAge, prunedByCount: 0)
    }

    let placeholders = keptIDs.map { _ in "?" }.joined(separator: ",")
    try db.execute(
      sql: "DELETE FROM activity_events WHERE id NOT IN (\(placeholders))",
      arguments: StatementArguments(keptIDs)
    )
    return ActivityRetentionResult(
      prunedByAge: prunedByAge,
      prunedByCount: try Int.fetchOne(db, sql: "SELECT changes()") ?? 0
    )
  }

  private func fetchRow(by id: String, in db: Database) throws -> Row {
    guard
      let row = try Row.fetchOne(
        db, sql: "SELECT * FROM activity_events WHERE id = ?", arguments: [id])
    else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH, message: "Missing activity_events row for id \(id)")
    }
    return row
  }

  private static func record(from row: Row) throws -> ActivityEventRecord {
    let occurredAt = try parseTimestamp(row["occurred_at"])
    let category: String = row["category"]
    let severity: String = row["severity"]
    let status: String = row["status"]
    let attentionState: String = row["attention_state"]
    let metadataString: String = row["metadata"]
    let actionID = (row["action_id"] as String?).map(ActionID.init(rawValue:))
    let diagnosticCode: String? = row["diagnostic_code"]
    let recovery: RecoveryKind? = (row["recovery"] as String?).flatMap(RecoveryKind.init(rawValue:))
    let durationMS: Int? = row["duration_ms"]
    let workspaceID: WorkspaceID? = (row["workspace_id"] as String?).flatMap(
      WorkspaceID.init(rawValue:))
    let workspaceTabID: WorkspaceTabID? = (row["workspace_tab_id"] as String?).flatMap(
      WorkspaceTabID.init(rawValue:))
    let paneID: PaneContentID? = (row["pane_id"] as String?).flatMap(PaneContentID.init(rawValue:))
    let paneIndexAtCreation: Int? = row["pane_index_at_creation"]
    let paneKind: PaneKind? = (row["pane_kind"] as String?).flatMap(PaneKind.init(rawValue:))
    let paneTitle: String? = row["pane_title"]
    let cwd: String? = row["cwd"]
    let repoPath: String? = row["repo_path"]
    let hostAlias: String? = row["host_alias"]
    let remoteContext: String? = row["remote_context"]
    let scopeType: ActivityEventScopeType? = (row["scope_type"] as String?).flatMap(
      ActivityEventScopeType.init(rawValue:))
    let scopeID: String? = row["scope_id"]
    let traceID: String? = row["trace_id"]
    let spanID: String? = row["span_id"]

    let draft = ActivityEventDraft(
      id: row["id"],
      occurredAt: occurredAt,
      category: try requiredEnum(category, as: ActivityEventCategory.self),
      eventType: row["event_type"],
      severity: try requiredEnum(severity, as: ActivityEventSeverity.self),
      status: try requiredEnum(status, as: ActivityEventStatus.self),
      summary: row["summary"],
      message: row["message"],
      actionID: actionID,
      diagnosticCode: diagnosticCode,
      recovery: recovery,
      durationMS: durationMS,
      attentionState: try requiredEnum(attentionState, as: ActivityAttentionState.self),
      context: ActivityEventContext(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        paneIndexAtCreation: paneIndexAtCreation,
        paneKind: paneKind,
        paneTitle: paneTitle,
        cwd: cwd,
        repoPath: repoPath,
        hostAlias: hostAlias,
        remoteContext: remoteContext,
        scopeType: scopeType,
        scopeID: scopeID
      ),
      metadata: try decodeMetadata(from: metadataString),
      traceID: traceID,
      spanID: spanID
    )

    return ActivityEventRecord(draft: draft)
  }

  private static func parseTimestamp(_ value: String) throws -> Date {
    if let occurredAt = timestampFormatterWithFractional().date(from: value)
      ?? timestampFormatterWithoutFractional().date(from: value)
    {
      return occurredAt
    }

    throw DatabaseError(
      resultCode: .SQLITE_MISMATCH,
      message: "Invalid activity_events.occurred_at timestamp"
    )
  }

  private static func decodeMetadata(from rawMetadata: String) throws -> [String:
    ActivityMetadataValue]
  {
    guard let data = rawMetadata.data(using: .utf8) else {
      return [:]
    }

    do {
      let decoded = try JSONDecoder().decode(
        [String: JSONMetadataValue].self,
        from: data
      )
      return decoded.mapValues(\.activityMetadataValue)
    } catch {
      return [:]
    }
  }

  private static func requiredEnum<T: RawRepresentable>(_ value: String, as type: T.Type) throws
    -> T
  where T.RawValue == String {
    guard let decoded = T(rawValue: value) else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH,
        message: "Invalid \(type) value"
      )
    }
    return decoded
  }

  private func serializeMetadata(_ metadata: [String: ActivityMetadataValue]) -> String {
    do {
      let pairs = try metadata.keys.sorted().map { key -> String in
        let encodedKey = try Self.encodeJSONValue(key)
        let encodedValue = try Self.encodeMetadataValue(metadata[key]!)
        return "\(encodedKey):\(encodedValue)"
      }
      let serialized = "{\(pairs.joined(separator: ","))}"
      if serialized.utf8.count <= redactor.limits.metadataJSONBytes { return serialized }
      // Attribution is required even when a custom cap is smaller than the reserved keys.
      let reserved = metadata.filter { Self.producerKeys.contains($0.key) }
      let data = try JSONSerialization.data(
        withJSONObject: reserved.mapValues { value -> Any in
          if case .string(let text) = value { return text }
          return NSNull()
        }, options: [.sortedKeys])
      return String(data: data, encoding: .utf8) ?? "{}"
    } catch {
      return "{}"
    }
  }

  private static func encodeMetadataValue(_ value: ActivityMetadataValue) throws -> String {
    switch value {
    case .string(let text):
      return try encodeJSONValue(text)
    case .number(let number):
      guard number.isFinite else {
        return "null"
      }
      return try encodeJSONValue(number)
    case .bool(let flag):
      return try encodeJSONValue(flag)
    case .null:
      return "null"
    }
  }

  private static func encodeJSONValue<T: Encodable>(_ value: T) throws -> String {
    let data = try JSONEncoder().encode(value)
    guard let string = String(data: data, encoding: .utf8) else {
      throw DatabaseError(
        resultCode: .SQLITE_MISUSE,
        message: "Failed to encode JSON value as UTF-8"
      )
    }
    return string
  }

  fileprivate static func timestampFormatter() -> ISO8601DateFormatter {
    timestampFormatterWithFractional()
  }

  fileprivate static func timestampFormatterWithFractional() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }

  fileprivate static func timestampFormatterWithoutFractional() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }
}

private struct FilterQuery {
  let whereSQL: String
  let values: [String]

  init(filter: ActivityEventFilter) {
    var clauses: [String] = []
    var values: [String] = []

    func add(_ clause: String, _ value: String) {
      clauses.append(clause)
      values.append(value)
    }

    if let category = filter.category {
      add("category = ?", category.rawValue)
    }
    if let severity = filter.severity {
      add("severity = ?", severity.rawValue)
    }
    if let status = filter.status {
      add("status = ?", status.rawValue)
    }
    if let actionID = filter.actionID {
      add("action_id = ?", actionID.rawValue)
    }
    if let paneID = filter.paneID {
      add("pane_id = ?", paneID.rawValue)
    }
    if let repoPath = filter.repoPath {
      add("repo_path = ?", repoPath)
    }
    if let hostAlias = filter.hostAlias {
      add("host_alias = ?", hostAlias)
    }
    if let since = filter.since {
      add("occurred_at >= ?", ActivityEventStore.timestampFormatter().string(from: since))
    }
    if let until = filter.until {
      add("occurred_at <= ?", ActivityEventStore.timestampFormatter().string(from: until))
    }

    whereSQL = clauses.isEmpty ? "" : " WHERE \(clauses.joined(separator: " AND "))"
    self.values = values
  }
}

private enum JSONMetadataValue: Decodable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null

  var activityMetadataValue: ActivityMetadataValue {
    switch self {
    case .string(let value):
      .string(value)
    case .number(let value):
      .number(value)
    case .bool(let value):
      .bool(value)
    case .null:
      .null
    }
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
      return
    }
    if let bool = try? container.decode(Bool.self) {
      self = .bool(bool)
      return
    }
    if let number = try? container.decode(Double.self) {
      self = .number(number)
      return
    }
    if let string = try? container.decode(String.self) {
      self = .string(string)
      return
    }
    throw DecodingError.dataCorruptedError(
      in: container,
      debugDescription: "Unsupported metadata value type"
    )
  }
}
