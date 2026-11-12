import Foundation
import IbudoCore

extension ServerFilesService {
  public func rebuild(_ request: LocalFileSearchIndexRequest) async -> LocalFileSearchIndexResult {
    struct Payload: Encodable, Sendable {
      let root: String
      let count: Int
      let depth: Int
      let milliseconds: Int
    }
    struct Summary: Decodable, Sendable {
      let skipped: Int
      let limited: Int
      let depth: Int
      let elapsed: Int
      let reasons: Set<FileSearchLimitReason>
    }
    struct Index: Decodable, Sendable {
      let token: String
      let pages: Int
      let summary: Summary
    }
    struct Page: Encodable, Sendable {
      let token: String
      let page: Int
      let root: String
    }
    struct Record: Decodable, Sendable {
      let path: String
      let kind: String
      let size: Int
      let modified: Double?
    }
    let root = try! FileSearchRootIdentity(
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      rootPath: (try? FileTreePolicy.validateLocalAbsolutePath(request.rootPath)) ?? "/",
      sourcePaneContentID: request.sourcePaneContentID, rootGeneration: request.rootGeneration,
      indexGeneration: request.indexGeneration, contentRevision: request.contentRevision)
    var records: [FileSearchRecord] = []
    var summary = FileSearchIndexSummary()
    var status: FileSearchIndexStatus
    var resultState: FileSearchResultState
    do {
      let owner = try await identity()
      let index = try await client.execute(
        method: "files.search",
        payload: Payload(
          root: request.rootPath, count: min(50_000, request.budget.maxRecordCount),
          depth: min(64, request.budget.maxDepthBelowRoot),
          milliseconds: min(10_000, request.budget.maxElapsedMilliseconds)), identity: owner,
        timeout: 15, returning: Index.self
      ).value
      guard index.pages >= 0, index.pages <= 196 else { throw ServerServiceError.invalidResponse }
      for page in 0..<index.pages {
        try Task.checkCancellation()
        let values = try await client.execute(
          method: "files.page",
          payload: Page(token: index.token, page: page, root: request.rootPath), identity: owner,
          returning: [Record].self
        ).value
        records += try values.map {
          try FileSearchRecord(
            rootPath: request.rootPath, absolutePath: $0.path,
            kind: Self.entryKind($0.kind, path: $0.path),
            byteSize: $0.kind == "file" ? $0.size : nil,
            modificationDate: $0.modified.map { Date(timeIntervalSince1970: $0) },
            generation: request.indexGeneration)
        }
      }
      summary = FileSearchIndexSummary(
        indexedCount: records.count, skippedCount: index.summary.skipped,
        limitedCount: index.summary.limited, maxDepthVisited: index.summary.depth,
        elapsedMilliseconds: index.summary.elapsed, limitReasons: index.summary.reasons)
      status = index.summary.reasons.isEmpty ? .ready(summary) : .limited(summary)
      resultState = index.summary.reasons.isEmpty ? .ready : .limited
    } catch {
      records = []
      status = .failed(.failedIndexing, nil)
      resultState = .failed
    }
    return LocalFileSearchIndexResult(
      rootIdentity: root, records: records, status: status,
      summary: summary,
      diagnostics: FileSearchDiagnostics(
        rootIdentity: root, status: status,
        summary: summary, resultState: resultState, executedOnMainThread: false))
  }
}
