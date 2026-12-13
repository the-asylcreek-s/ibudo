import Foundation
import IbudoCore

public struct FileSearchQueryResult: Equatable, Sendable {
  public let root: FileSearchRootIdentity
  public let query: FileSearchQuery
  public let results: [FileSearchResult]

  public init(
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    results: [FileSearchResult]
  ) {
    self.root = root
    self.query = query
    self.results = results
  }
}

public struct FileSearchQueryService: Sendable {
  public init() {}

  public func query(
    records: [FileSearchRecord],
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    limit: Int
  ) async throws -> FileSearchQueryResult {
    let work = Task.detached {
      try Self.execute(records: records, root: root, query: query, limit: limit)
    }

    return try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }

  private static func execute(
    records: [FileSearchRecord],
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    limit: Int,
    synchronization: FileSearchQueryTestSynchronization? = nil
  ) throws -> FileSearchQueryResult {
    let resultLimit = min(query.limit, FileSearchPolicy.clampedQueryLimit(limit))
    let prepared = FileSearchPolicy.PreparedQuery(query)
    let requiresMatch = !query.normalizedText.isEmpty
    var best = FileSearchBoundedSelection<FileSearchResult>(
      limit: resultLimit, isBetter: Self.isRankedBefore)
    var didStartCandidateProcessing = false

    for record in records {
      try Task.checkCancellation()
      if !didStartCandidateProcessing {
        didStartCandidateProcessing = true
        synchronization?.candidateProcessingDidStart?()
        try Task.checkCancellation()
      }
      guard
        record.rootPath == root.rootPath,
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
    synchronization?.rankingDidFinish?()
    try Task.checkCancellation()
    return FileSearchQueryResult(root: root, query: query, results: best.elements)
  }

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
}

struct FileSearchQueryTestSynchronization: Sendable {
  let candidateProcessingDidStart: (@Sendable () -> Void)?
  let rankingDidFinish: (@Sendable () -> Void)?

  init(
    candidateProcessingDidStart: (@Sendable () -> Void)? = nil,
    rankingDidFinish: (@Sendable () -> Void)? = nil
  ) {
    self.candidateProcessingDidStart = candidateProcessingDidStart
    self.rankingDidFinish = rankingDidFinish
  }
}

extension FileSearchQueryService {
  func queryForTesting(
    records: [FileSearchRecord],
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    limit: Int,
    synchronization: FileSearchQueryTestSynchronization
  ) async throws -> FileSearchQueryResult {
    let work = Task.detached {
      try Self.execute(
        records: records, root: root, query: query, limit: limit, synchronization: synchronization)
    }

    return try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }
}
