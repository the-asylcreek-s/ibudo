import Foundation
import IbudoCore
import Observation

struct FileSearchRuntimeSnapshot: Equatable, Sendable {
  var root: FileSearchRootIdentity
  var status: FileSearchIndexStatus
  var records: [FileSearchRecord]
  var query: FileSearchQuery
  var results: [FileSearchResult]
  var hasAcceptedQueryPresentation: Bool
  var isSearching: Bool
}

private struct FileSearchPresentationRoot: Hashable {
  let rootPath: String

  init(_ root: FileSearchRootIdentity) {
    rootPath = root.rootPath
  }
}

private struct FileSearchPresentationSnapshot {
  var query: FileSearchQuery
  var status: FileSearchIndexStatus
  var results: [FileSearchResult]
  var hasAcceptedQueryPresentation: Bool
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
  private(set) var hasAcceptedQueryPresentation = false
  private(set) var isSearching = false
  private(set) var queryGeneration = FileSearchQueryGeneration.initial
  private(set) var isClosed = false
  private(set) var isRootActive = true
  private(set) var restoredInactiveRoot = false
  @ObservationIgnored private var presentationSnapshots:
    [FileSearchPresentationRoot: FileSearchPresentationSnapshot] = [:]
  @ObservationIgnored private var presentationAccessOrder: [FileSearchPresentationRoot] = []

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
      results: results,
      hasAcceptedQueryPresentation: hasAcceptedQueryPresentation,
      isSearching: isSearching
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

  func rootSearchCandidateRecordSnapshot() -> [FileSearchRecord] {
    rootSearchCandidateRecordCache
  }

  /// Scores the cached candidates away from the main actor; the array is copy-on-write, so handing
  /// it to the task copies nothing.
  func rootSearchCandidateRecords(
    matching rawQuery: String,
    limit: Int = FileSearchPolicy.defaultQueryLimit
  ) async -> [FileSearchRecord] {
    guard limit > 0 else {
      return []
    }
    let query = FileSearchQuery(rawText: rawQuery, includeHidden: true, includeStaticNoise: true)
    let resultLimit = FileSearchPolicy.clampedQueryLimit(limit)
    let candidates = rootSearchCandidateRecordCache
    guard !query.normalizedText.isEmpty else {
      return Array(candidates.prefix(resultLimit))
    }
    let task = Task.detached(priority: .userInitiated) {
      Self.bestMatches(in: candidates, query: query, limit: resultLimit)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private nonisolated static func bestMatches(
    in candidates: [FileSearchRecord],
    query: FileSearchQuery,
    limit: Int
  ) -> [FileSearchRecord] {
    let prepared = FileSearchPolicy.PreparedQuery(query)
    var best = FileSearchBoundedSelection<FileSearchResult>(limit: limit) { lhs, rhs in
      if lhs.score != rhs.score {
        return lhs.score > rhs.score
      }
      if lhs.record.relativePath != rhs.record.relativePath {
        return lhs.record.relativePath < rhs.record.relativePath
      }
      return lhs.record.id.rawValue < rhs.record.id.rawValue
    }
    for (index, record) in candidates.enumerated() {
      if index & 0xFF == 0, Task.isCancelled {
        return []
      }
      let score = FileSearchPolicy.score(record: record, prepared: prepared)
      if score > 0 {
        best.insert(FileSearchResult(record: record, score: score))
      }
    }
    return best.elements.map(\.record)
  }

  func retarget(rootContext: FileTreeRootContext) throws -> FileSearchRootIdentity {
    if let rootIdentity, hasSameActiveScope(rootIdentity, rootContext) {
      return retarget(rootIdentity: rootIdentity)
    }
    return try retarget(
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
    let wasInactive = !isRootActive
    isClosed = false
    isRootActive = true
    restoredInactiveRoot = false
    workspaceID = identity.workspaceID
    workspaceTabID = identity.workspaceTabID

    if rootIdentity == identity {
      if wasInactive {
        restoredInactiveRoot = restorePresentation(for: identity)
      }
      return identity
    }

    if let rootIdentity, hasSameActiveScope(rootIdentity, identity) {
      self.rootIdentity = identity
      isSearching = false
      if wasInactive {
        restoredInactiveRoot = restorePresentation(for: identity)
      }
      return identity
    }

    if !wasInactive {
      cacheCurrentPresentation()
    }
    queryGeneration = queryGeneration.next()
    results = []
    hasAcceptedQueryPresentation = false
    isSearching = false
    replaceRecords([], root: identity)
    status = .idle
    rootIdentity = identity
    restoredInactiveRoot = restorePresentation(for: identity)
    evictInactivePresentations(activeRoot: FileSearchPresentationRoot(identity))
    return identity
  }

  func markUnavailable(
    _ reason: FileSearchUnavailableReason,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) {
    if isRootActive {
      cacheCurrentPresentation()
    }
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    rootIdentity = nil
    status = .unavailable(reason)
    clearRecords()
    results = []
    hasAcceptedQueryPresentation = false
    isSearching = false
    restoredInactiveRoot = false
    isRootActive = false
    queryGeneration = queryGeneration.next()
  }

  func deactivate() {
    guard isRootActive, rootIdentity != nil else {
      return
    }
    cacheCurrentPresentation()
    isRootActive = false
    restoredInactiveRoot = false
    status = .idle
    clearRecords()
    results = []
    hasAcceptedQueryPresentation = false
    isSearching = false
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
    hasAcceptedQueryPresentation = false
    isSearching = false
    query = FileSearchQuery(rawText: "")
    queryGeneration = queryGeneration.next()
    removePresentation(for: root)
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

  func nextIndexRoot() -> FileSearchRootIdentity? {
    guard let current = rootIdentity else { return nil }
    return try? FileSearchRootIdentity(
      workspaceID: current.workspaceID,
      workspaceTabID: current.workspaceTabID,
      rootPath: current.rootPath,
      sourcePaneContentID: current.sourcePaneContentID,
      rootGeneration: current.rootGeneration,
      indexGeneration: current.indexGeneration.next(),
      contentRevision: current.contentRevision.next()
    )
  }

  func markActiveRootStale(root: FileSearchRootIdentity, summary: FileSearchIndexSummary) {
    rootIdentity = root
    status = .stale(summary)
    queryGeneration = queryGeneration.next()
    isSearching = false
  }

  func applySearchResult(
    requestIdentity: FileSearchRequestIdentity,
    query: FileSearchQuery,
    status _: FileSearchIndexStatus,
    results: [FileSearchResult]
  ) -> Bool {
    guard
      rootIdentity == requestIdentity.rootIdentity,
      queryGeneration == requestIdentity.queryGeneration
    else {
      return false
    }
    self.query = query
    self.results = Array(results.prefix(query.limit))
    hasAcceptedQueryPresentation = true
    isSearching = false
    cacheCurrentPresentation()
    return true
  }

  func beginSearch(
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    preservingAcceptedPresentation: Bool = false
  )
    -> FileSearchRequestIdentity?
  {
    guard accepts(root) else {
      return nil
    }
    if self.query != query {
      results = []
    }
    if !preservingAcceptedPresentation {
      hasAcceptedQueryPresentation = false
    }
    self.query = query
    queryGeneration = queryGeneration.next()
    guard !query.normalizedText.isEmpty else {
      isSearching = false
      cacheCurrentPresentation()
      return nil
    }
    isSearching = true
    cacheCurrentPresentation()
    return FileSearchRequestIdentity(rootIdentity: root, queryGeneration: queryGeneration)
  }

  func applySearchFailure(
    requestIdentity: FileSearchRequestIdentity,
    query: FileSearchQuery
  ) -> Bool {
    guard
      rootIdentity == requestIdentity.rootIdentity,
      queryGeneration == requestIdentity.queryGeneration,
      self.query == query
    else {
      return false
    }
    switch status {
    case .queued, .indexing, .stale:
      break
    case .idle, .ready, .limited, .failed, .unavailable:
      status = .failed(.failedQuery, nil)
    }
    isSearching = false
    cacheCurrentPresentation()
    return true
  }

  func advanceQueryGeneration() -> FileSearchQueryGeneration {
    queryGeneration = queryGeneration.next()
    isSearching = false
    return queryGeneration
  }

  func close() {
    isClosed = true
    isRootActive = false
    rootIdentity = nil
    status = .unavailable(.noSelectedRoot)
    clearRecords()
    results = []
    hasAcceptedQueryPresentation = false
    isSearching = false
    restoredInactiveRoot = false
    presentationSnapshots = [:]
    presentationAccessOrder = []
    queryGeneration = queryGeneration.next()
  }

  func accepts(_ root: FileSearchRootIdentity) -> Bool {
    rootIdentity == root && isRootActive && !isClosed
  }

  private func replaceRecords(_ records: [FileSearchRecord], root: FileSearchRootIdentity) {
    self.records = records
    rootSearchCandidateRecordCache = Self.rootSearchCandidateRecords(root: root, records: records)
  }

  private func clearRecords() {
    records = []
    rootSearchCandidateRecordCache = []
  }

  private func cacheCurrentPresentation() {
    guard let rootIdentity else {
      return
    }
    let root = FileSearchPresentationRoot(rootIdentity)
    presentationSnapshots[root] = FileSearchPresentationSnapshot(
      query: query,
      status: status,
      results: Array(results.prefix(query.limit)),
      hasAcceptedQueryPresentation: hasAcceptedQueryPresentation
    )
    touchPresentation(root)
    evictInactivePresentations(activeRoot: root)
  }

  private func restorePresentation(for rootIdentity: FileSearchRootIdentity) -> Bool {
    let root = FileSearchPresentationRoot(rootIdentity)
    guard let snapshot = presentationSnapshots[root] else {
      return false
    }
    touchPresentation(root)
    guard snapshot.query == query else {
      return true
    }
    status = snapshot.status
    results = snapshot.results.filter { $0.record.rootPath == rootIdentity.rootPath }
    hasAcceptedQueryPresentation = snapshot.hasAcceptedQueryPresentation
    return true
  }

  private func removePresentation(for rootIdentity: FileSearchRootIdentity) {
    let root = FileSearchPresentationRoot(rootIdentity)
    presentationSnapshots[root] = nil
    presentationAccessOrder.removeAll { $0 == root }
  }

  private func touchPresentation(_ root: FileSearchPresentationRoot) {
    presentationAccessOrder.removeAll { $0 == root }
    presentationAccessOrder.append(root)
  }

  private func evictInactivePresentations(activeRoot: FileSearchPresentationRoot?) {
    while presentationSnapshots.count > 8 {
      guard
        let index = presentationAccessOrder.firstIndex(where: {
          $0 != activeRoot && presentationSnapshots[$0] != nil
        })
      else {
        return
      }
      presentationSnapshots[presentationAccessOrder.remove(at: index)] = nil
    }
  }

  private func hasSameActiveScope(
    _ lhs: FileSearchRootIdentity,
    _ rhs: FileSearchRootIdentity
  ) -> Bool {
    lhs.workspaceID == rhs.workspaceID
      && lhs.workspaceTabID == rhs.workspaceTabID
      && lhs.rootPath == rhs.rootPath
      && lhs.sourcePaneContentID == rhs.sourcePaneContentID
      && lhs.rootGeneration == rhs.rootGeneration
  }

  private func hasSameActiveScope(
    _ root: FileSearchRootIdentity,
    _ context: FileTreeRootContext
  ) -> Bool {
    root.workspaceID == context.workspaceID
      && root.workspaceTabID == context.workspaceTabID
      && root.rootPath == context.rootPath
      && root.sourcePaneContentID == context.sourcePaneContentID
      && root.rootGeneration == context.contextGeneration
  }

  private nonisolated static func rootSearchCandidateRecords(
    root: FileSearchRootIdentity,
    records: [FileSearchRecord]
  ) -> [FileSearchRecord] {
    var candidates: [FileSearchRecord] = []
    candidates.reserveCapacity(min(records.count, FileSearchPolicy.defaultScannerRecordLimit))
    for record in records {
      guard candidates.count < FileSearchPolicy.defaultScannerRecordLimit else {
        break
      }
      guard !record.isHidden, !record.isStaticNoise,
        record.rootPath == root.rootPath, record.kind == .file
      else {
        continue
      }
      candidates.append(record)
    }
    return candidates
  }
}
