import Foundation
import IbudoCore

public struct FileSearchMirrorResult: Equatable, Sendable {
  /// The snapshot revision the query ran against.
  public let revision: Int
  public let query: FileSearchQuery
  public let results: [FileSearchResult]

  public init(revision: Int, query: FileSearchQuery, results: [FileSearchResult]) {
    self.revision = revision
    self.query = query
    self.results = results
  }
}

/// What changed under a root since the mirror's last update: records to add or replace, and the
/// relative paths of records to drop.
public struct FileSearchDelta: Sendable, Equatable {
  public var upserts: [FileSearchRecord]
  public var removedRelativePaths: [String]

  public init(upserts: [FileSearchRecord] = [], removedRelativePaths: [String] = []) {
    self.upserts = upserts
    self.removedRelativePaths = removedRelativePaths
  }

  public var isEmpty: Bool { upserts.isEmpty && removedRelativePaths.isEmpty }
}

public struct FileSearchMirrorUpdate: Sendable, Equatable {
  public let revision: Int
  public let recordCount: Int
}

/// The records of one search root, held and ranked off the main actor. Local and forwarded
/// workspaces both fill it; callers observe the revision number of `replace` and `apply`, never
/// the records.
/// A query runs on the actor, so it delays later calls: it checks for cancellation as it scores.
public actor FileSearchMirror {
  private var records: [FileSearchRecord]
  /// Where each record sits, built by the first delta and kept after: `replace` drops it.
  private var positions: [String: Int]?
  private var revision: Int
  private let hooks: QueryHooks

  public init(records: [FileSearchRecord] = []) {
    self.records = records
    revision = records.isEmpty ? 0 : 1
    hooks = QueryHooks()
  }

  init(records: [FileSearchRecord] = [], hooks: QueryHooks) {
    self.records = records
    revision = records.isEmpty ? 0 : 1
    self.hooks = hooks
  }

  /// Swaps in a whole snapshot. Returns the new revision.
  @discardableResult
  public func replace(records: [FileSearchRecord]) -> Int {
    self.records = records
    positions = nil
    revision += 1
    return revision
  }

  /// Adds, replaces and drops records in place. An empty delta changes nothing, not the revision.
  @discardableResult
  public func apply(delta: FileSearchDelta) -> FileSearchMirrorUpdate {
    guard !delta.isEmpty else {
      return FileSearchMirrorUpdate(revision: revision, recordCount: records.count)
    }
    var positions =
      positions
      ?? Dictionary(
        records.enumerated().map { ($1.relativePath, $0) }, uniquingKeysWith: { _, last in last })
    self.positions = nil  // so the mutations below do not copy the table
    for path in delta.removedRelativePaths {
      guard let index = positions.removeValue(forKey: path) else { continue }
      let last = records.count - 1
      if index != last {
        records[index] = records[last]
        positions[records[index].relativePath] = index
      }
      records.removeLast()
    }
    for record in delta.upserts {
      if let index = positions[record.relativePath] {
        records[index] = record
      } else {
        positions[record.relativePath] = records.count
        records.append(record)
      }
    }
    self.positions = positions
    revision += 1
    return FileSearchMirrorUpdate(revision: revision, recordCount: records.count)
  }

  /// `filesOnly` drops folders, for callers that open files.
  public func query(
    _ query: FileSearchQuery, limit: Int, filesOnly: Bool = false
  ) throws -> FileSearchMirrorResult {
    let resultLimit = min(query.limit, FileSearchPolicy.clampedQueryLimit(limit))
    let prepared = FileSearchPolicy.PreparedQuery(query)
    let requiresMatch = !query.normalizedText.isEmpty
    var best = FileSearchBoundedSelection<FileSearchResult>(
      limit: resultLimit, isBetter: Self.isRankedBefore)

    for (index, record) in records.enumerated() {
      if index & Self.cancellationCheckMask == 0 {
        try Task.checkCancellation()
        if index == 0 { hooks.candidateProcessingDidStart?() }
        try Task.checkCancellation()
      }
      guard
        !filesOnly || record.kind == .file,
        query.includeHidden || !record.isHidden,
        query.includeStaticNoise || !record.isStaticNoise
      else {
        continue
      }
      let score = FileSearchPolicy.score(record: record, prepared: prepared)
      guard !requiresMatch || score > 0 else {
        continue
      }
      best.insert(FileSearchResult(record: record, score: score))
    }

    try Task.checkCancellation()
    hooks.rankingDidFinish?()
    try Task.checkCancellation()
    return FileSearchMirrorResult(revision: revision, query: query, results: best.elements)
  }

  /// The searchable files (not hidden, not static noise) at these relative paths.
  public func searchableFiles(atRelativePaths paths: Set<String>) throws -> [FileSearchRecord] {
    guard !paths.isEmpty else { return [] }
    var found: [FileSearchRecord] = []
    for (index, record) in records.enumerated() {
      if index & Self.cancellationCheckMask == 0 { try Task.checkCancellation() }
      if record.kind == .file, !record.isHidden, !record.isStaticNoise,
        paths.contains(record.relativePath)
      {
        found.append(record)
      }
    }
    return found
  }

  func recordsForTesting() -> [FileSearchRecord] { records }

  /// A few thousand records between checks keeps cancellation prompt without taxing the loop.
  private static let cancellationCheckMask = 0xFFF

  private static func isRankedBefore(_ lhs: FileSearchResult, _ rhs: FileSearchResult) -> Bool {
    if lhs.score != rhs.score {
      return lhs.score > rhs.score
    }
    // Without a modification date a file counts as oldest; then the shorter path is closer to the root.
    let lhsDate = lhs.record.modificationDate ?? .distantPast
    let rhsDate = rhs.record.modificationDate ?? .distantPast
    if lhsDate != rhsDate {
      return lhsDate > rhsDate
    }
    let lhsLength = lhs.record.relativePath.utf8.count
    let rhsLength = rhs.record.relativePath.utf8.count
    if lhsLength != rhsLength {
      return lhsLength < rhsLength
    }
    if lhs.record.relativePath != rhs.record.relativePath {
      return lhs.record.relativePath < rhs.record.relativePath
    }
    return lhs.record.id.rawValue < rhs.record.id.rawValue
  }

  struct QueryHooks: Sendable {
    var candidateProcessingDidStart: (@Sendable () -> Void)?
    var rankingDidFinish: (@Sendable () -> Void)?

    init(
      candidateProcessingDidStart: (@Sendable () -> Void)? = nil,
      rankingDidFinish: (@Sendable () -> Void)? = nil
    ) {
      self.candidateProcessingDidStart = candidateProcessingDidStart
      self.rankingDidFinish = rankingDidFinish
    }
  }
}
