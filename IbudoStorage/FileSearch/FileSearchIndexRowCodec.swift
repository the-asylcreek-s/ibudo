import Foundation
import GRDB
import IbudoCore

enum FileSearchIndexRowCodec {
  struct StoredStatus {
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

  static func record(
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

  static func rootIdentity(from row: Row) throws -> FileSearchRootIdentity {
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

  static func status(from row: Row) throws -> FileSearchIndexStatus {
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

  static func summary(from row: Row) throws -> FileSearchIndexSummary {
    try FileSearchIndexSummary(
      indexedCount: row["indexed_count"],
      skippedCount: row["skipped_count"],
      limitedCount: row["limited_count"],
      maxDepthVisited: row["max_depth_visited"],
      elapsedMilliseconds: row["elapsed_milliseconds"],
      limitReasons: decodeLimitReasons(row["limit_reasons"])
    )
  }

  static func encodeLimitReasons(_ reasons: Set<FileSearchLimitReason>) throws -> String {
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
    let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    if let date = try? style.parse(value), style.format(date) == value {
      // Canonical stored timestamps avoid ICU parsing. Match its Unix-millisecond rounding.
      return Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1_000).rounded() / 1_000)
    }
    // Preserve the existing parser's handling of other timestamp formats and corrupt values.
    guard let date = timestampFormatter.date(from: value) else {
      throw DatabaseError(
        resultCode: .SQLITE_MISMATCH,
        message: "Invalid search_records.\(columnName) timestamp"
      )
    }
    return date
  }

  static func timestampFormatter() -> ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }
}
