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
    limit: Int
  ) throws -> FileSearchQueryResult {
    let resultLimit = min(query.limit, FileSearchPolicy.clampedQueryLimit(limit))
    var results: [FileSearchResult] = []
    results.reserveCapacity(min(records.count, resultLimit))

    for record in records {
      try Task.checkCancellation()
      if let result = result(record: record, root: root, query: query) {
        results.append(result)
      }
    }

    try Task.checkCancellation()
    sort(&results)
    try Task.checkCancellation()
    return result(root: root, query: query, results: results, limit: resultLimit)
  }

  private static func result(
    record: FileSearchRecord,
    root: FileSearchRootIdentity,
    query: FileSearchQuery
  ) -> FileSearchResult? {
    guard
      record.rootPath == root.rootPath,
      query.includeHidden || !record.isHidden,
      query.includeStaticNoise || !record.isStaticNoise
    else {
      return nil
    }
    let score = FileSearchPolicy.score(record: record, query: query)
    guard query.normalizedText.isEmpty || score > 0 else {
      return nil
    }
    return FileSearchResult(record: record, score: score)
  }

  private static func sort(_ results: inout [FileSearchResult]) {
    results.sort { lhs, rhs in
      if lhs.score != rhs.score {
        return lhs.score > rhs.score
      }
      // Without a modification date a file counts as oldest; then the shorter path is closer to the root.
      let lhsDate = lhs.record.modificationDate ?? .distantPast
      let rhsDate = rhs.record.modificationDate ?? .distantPast
      if lhsDate != rhsDate {
        return lhsDate > rhsDate
      }
      if lhs.record.relativePath.count != rhs.record.relativePath.count {
        return lhs.record.relativePath.count < rhs.record.relativePath.count
      }
      if lhs.record.relativePath != rhs.record.relativePath {
        return lhs.record.relativePath < rhs.record.relativePath
      }
      return lhs.record.id.rawValue < rhs.record.id.rawValue
    }
  }

  private static func result(
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    results: [FileSearchResult],
    limit: Int
  ) -> FileSearchQueryResult {
    FileSearchQueryResult(
      root: root,
      query: query,
      results: Array(results.prefix(limit))
    )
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
      let resultLimit = min(query.limit, FileSearchPolicy.clampedQueryLimit(limit))
      var results: [FileSearchResult] = []
      results.reserveCapacity(min(records.count, resultLimit))
      var didStartCandidateProcessing = false

      for record in records {
        try Task.checkCancellation()
        if !didStartCandidateProcessing {
          didStartCandidateProcessing = true
          synchronization.candidateProcessingDidStart?()
          try Task.checkCancellation()
        }
        if let result = Self.result(record: record, root: root, query: query) {
          results.append(result)
        }
      }

      try Task.checkCancellation()
      Self.sort(&results)
      synchronization.rankingDidFinish?()
      try Task.checkCancellation()
      return Self.result(root: root, query: query, results: results, limit: resultLimit)
    }

    return try await withTaskCancellationHandler {
      try await work.value
    } onCancel: {
      work.cancel()
    }
  }
}
