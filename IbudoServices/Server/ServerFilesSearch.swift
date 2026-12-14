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
      let pages: [[Record]] = try await fetchPages(
        token: index.token, pages: index.pages, root: request.rootPath, owner: owner
      ) { try Task.checkCancellation() }
      for values in pages {
        records += try values.map {
          try Self.searchRecord(
            path: $0.path, kind: $0.kind, size: $0.size, modified: $0.modified, root: root.rootPath,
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

  /// The owner joins every path under the root, so a path normally needs no validation, which costs
  /// several path splits per record on a 50k index. An unclean path still goes the validating way.
  static func searchRecord(
    path: String, kind: String, size: Int, modified: Double?, root: String,
    generation: FileSearchIndexGeneration
  ) throws -> FileSearchRecord {
    let recordKind = entryKind(kind, path: path)
    let byteSize = kind == "file" ? size : nil
    let modificationDate = modified.map { Date(timeIntervalSince1970: $0) }
    let prefix = root == "/" ? "/" : root + "/"
    guard path.hasPrefix(prefix), path.count > prefix.count else {
      return try FileSearchRecord(
        rootPath: root, absolutePath: path, kind: recordKind, byteSize: byteSize,
        modificationDate: modificationDate, generation: generation)
    }
    let relativePath = String(path.dropFirst(prefix.count))
    guard isCleanRelativePath(relativePath) else {
      return try FileSearchRecord(
        rootPath: root, absolutePath: path, kind: recordKind, byteSize: byteSize,
        modificationDate: modificationDate, generation: generation)
    }
    let basename = relativePath.lastIndex(of: "/").map { String(relativePath[relativePath.index(after: $0)...]) }
      ?? relativePath
    return FileSearchRecord(
      validatedRootPath: root, absolutePath: path, relativePath: relativePath, basename: basename,
      kind: recordKind, byteSize: byteSize, modificationDate: modificationDate,
      isHidden: FileSearchPolicy.isHiddenRelativePath(relativePath),
      isStaticNoise: FileSearchPolicy.isStaticNoiseRelativePath(relativePath),
      generation: generation)
  }

  /// No empty, `.` or `..` component and no NUL byte.
  private static func isCleanRelativePath(_ path: String) -> Bool {
    var componentLength = 0
    var dots = 0
    for byte in path.utf8 {
      switch byte {
      case 0: return false
      case UInt8(ascii: "/"):
        if componentLength == 0 || dots == componentLength && dots <= 2 { return false }
        componentLength = 0
        dots = 0
      default:
        componentLength += 1
        if byte == UInt8(ascii: ".") { dots += 1 }
      }
    }
    return componentLength > 0 && !(dots == componentLength && dots <= 2)
  }
}
