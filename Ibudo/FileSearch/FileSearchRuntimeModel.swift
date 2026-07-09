import Foundation
import IbudoCore
import Observation

struct FileSearchRuntimeSnapshot: Equatable, Sendable {
  var root: FileSearchRootIdentity
  var status: FileSearchIndexStatus
  var records: [FileSearchRecord]
  var query: FileSearchQuery
  var results: [FileSearchResult]
}

@MainActor
@Observable
final class FileSearchRuntimeModel {
  private(set) var workspaceID: WorkspaceID
  private(set) var workspaceTabID: WorkspaceTabID
  private(set) var rootIdentity: FileSearchRootIdentity?
  private(set) var status: FileSearchIndexStatus = .unavailable(.noSelectedRoot)
  private(set) var records: [FileSearchRecord] = []
  private(set) var rootSearchCandidateRecordCache: [FileSearchRecord] = []
  private(set) var query = FileSearchQuery(rawText: "")
  private(set) var results: [FileSearchResult] = []
  private(set) var queryGeneration = FileSearchQueryGeneration.initial
  private(set) var isClosed = false

  init(workspaceID: WorkspaceID, workspaceTabID: WorkspaceTabID) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
  }

  var snapshot: FileSearchRuntimeSnapshot? {
    guard let rootIdentity else {
      return nil
    }
    return FileSearchRuntimeSnapshot(
      root: rootIdentity,
      status: status,
      records: records,
      query: query,
      results: results
    )
  }

  func rootSearchCandidateRecords(limit: Int = FileSearchPolicy.defaultQueryLimit)
    -> [FileSearchRecord]
  {
    guard limit > 0 else {
      return []
    }

    return Array(rootSearchCandidateRecordCache.prefix(limit))
  }

  func rootSearchCandidateRecords(
    matching rawQuery: String,
    limit: Int = FileSearchPolicy.defaultQueryLimit
  ) -> [FileSearchRecord] {
    guard limit > 0 else {
      return []
    }
    let query = FileSearchQuery(rawText: rawQuery, includeHidden: true, includeStaticNoise: true)
    let resultLimit = FileSearchPolicy.clampedQueryLimit(limit)
    guard !query.normalizedText.isEmpty else {
      return Array(rootSearchCandidateRecordCache.prefix(resultLimit))
    }

    return Array(
      rootSearchCandidateRecordCache
        .map { record in
          FileSearchResult(
            record: record, score: FileSearchPolicy.score(record: record, query: query))
        }
        .filter { $0.score > 0 }
        .sorted { lhs, rhs in
          if lhs.score != rhs.score {
            return lhs.score > rhs.score
          }
          if lhs.record.relativePath != rhs.record.relativePath {
            return lhs.record.relativePath < rhs.record.relativePath
          }
          return lhs.record.id.rawValue < rhs.record.id.rawValue
        }
        .map(\.record)
        .prefix(resultLimit)
    )
  }

  func retarget(rootContext: FileTreeRootContext) throws -> FileSearchRootIdentity {
    try retarget(
      rootIdentity: FileSearchRootIdentity(
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID,
        rootPath: rootContext.rootPath,
        sourcePaneContentID: rootContext.sourcePaneContentID,
        rootGeneration: rootContext.contextGeneration
      )
    )
  }

  func retarget(rootIdentity identity: FileSearchRootIdentity) -> FileSearchRootIdentity {
    isClosed = false
    workspaceID = identity.workspaceID
    workspaceTabID = identity.workspaceTabID

    if rootIdentity == identity {
      return identity
    }

    queryGeneration = queryGeneration.next()
    query = FileSearchQuery(rawText: "")
    results = []
    replaceRecords([], root: identity)
    status = .idle
    rootIdentity = identity
    return identity
  }

  func markUnavailable(
    _ reason: FileSearchUnavailableReason,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    rootIdentity = nil
    status = .unavailable(reason)
    clearRecords()
    results = []
    queryGeneration = queryGeneration.next()
  }

  func publishStored(
    root: FileSearchRootIdentity, status: FileSearchIndexStatus, records: [FileSearchRecord]
  ) {
    guard accepts(root) else {
      return
    }
    self.status = status
    replaceRecords(records, root: root)
  }

  func clearIndex(root: FileSearchRootIdentity) -> Bool {
    guard accepts(root) else {
      return false
    }
    status = .idle
    clearRecords()
    results = []
    query = FileSearchQuery(rawText: "")
    queryGeneration = queryGeneration.next()
    return true
  }

  func markQueued(root: FileSearchRootIdentity) {
    guard accepts(root) else {
      return
    }
    status = .queued
  }

  func markIndexing(
    root: FileSearchRootIdentity, summary: FileSearchIndexSummary = FileSearchIndexSummary()
  ) {
    guard accepts(root) else {
      return
    }
    status = .indexing(summary)
  }

  func applyIndexResult(
    root: FileSearchRootIdentity, status: FileSearchIndexStatus, records: [FileSearchRecord]
  ) -> Bool {
    guard accepts(root) else {
      return false
    }
    self.status = status
    switch status {
    case .ready, .limited:
      replaceRecords(records, root: root)
    case .failed:
      break
    default:
      replaceRecords(records, root: root)
    }
    return true
  }

  func markActiveRootStale(summary: FileSearchIndexSummary) -> FileSearchRootIdentity? {
    guard let current = rootIdentity else {
      return nil
    }
    let next: FileSearchRootIdentity
    do {
      next = try FileSearchRootIdentity(
        workspaceID: current.workspaceID,
        workspaceTabID: current.workspaceTabID,
        rootPath: current.rootPath,
        sourcePaneContentID: current.sourcePaneContentID,
        rootGeneration: current.rootGeneration,
        indexGeneration: current.indexGeneration.next(),
        contentRevision: current.contentRevision.next()
      )
    } catch {
      return nil
    }
    rootIdentity = next
    status = .stale(summary)
    queryGeneration = queryGeneration.next()
    return next
  }

  func applySearchResult(
    requestIdentity: FileSearchRequestIdentity,
    query: FileSearchQuery,
    status: FileSearchIndexStatus,
    results: [FileSearchResult]
  ) -> Bool {
    guard
      rootIdentity == requestIdentity.rootIdentity,
      queryGeneration == requestIdentity.queryGeneration
    else {
      return false
    }
    self.query = query
    self.status = status
    self.results = results
    return true
  }

  func advanceQueryGeneration() -> FileSearchQueryGeneration {
    queryGeneration = queryGeneration.next()
    return queryGeneration
  }

  func close() {
    isClosed = true
    rootIdentity = nil
    status = .unavailable(.noSelectedRoot)
    clearRecords()
    results = []
    queryGeneration = queryGeneration.next()
  }

  func accepts(_ root: FileSearchRootIdentity) -> Bool {
    rootIdentity == root && !isClosed
  }

  private func replaceRecords(_ records: [FileSearchRecord], root: FileSearchRootIdentity) {
    self.records = records
    rootSearchCandidateRecordCache = Self.rootSearchCandidateRecords(root: root, records: records)
  }

  private func clearRecords() {
    records = []
    rootSearchCandidateRecordCache = []
  }

  private static func rootSearchCandidateRecords(
    root: FileSearchRootIdentity,
    records: [FileSearchRecord]
  ) -> [FileSearchRecord] {
    var candidates: [FileSearchRecord] = []
    candidates.reserveCapacity(min(records.count, FileSearchPolicy.defaultScannerRecordLimit))
    for record in records {
      guard candidates.count < FileSearchPolicy.defaultScannerRecordLimit else {
        break
      }
      guard record.rootPath == root.rootPath, record.kind == .file else {
        continue
      }
      candidates.append(record)
    }
    return candidates
  }
}
