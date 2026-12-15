import Foundation
import IbudoCore

extension ServerFilesService {
  private struct IndexRecordWire: Decodable, Sendable {
    let p: String
    let k: String
    let s: Int
    let m: Double?
  }

  /// Opens the root's search index on the server and reads its snapshot. The server builds the
  /// index on the first request and keeps it current; the result's `feed` continues from the
  /// snapshot, and is nil for a root the server scans but does not watch (the home folder).
  public func rebuild(_ request: LocalFileSearchIndexRequest) async -> LocalFileSearchIndexResult {
    struct Payload: Encodable, Sendable { let root: String }
    struct Opened: Decodable, Sendable {
      let generation: String
      let cursor: UInt64
      let token: String
      let pages: Int
      let limited: [FileSearchLimitReason]
      let watching: Bool
      let skipped: Int
      let depth: Int
      let elapsed: Int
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
    var feed: FileSearchIndexFeedToken?
    do {
      let owner = try await identity()
      let opened = try await client.execute(
        method: "files.index.open", payload: Payload(root: request.rootPath), identity: owner,
        timeout: 15, returning: Opened.self
      ).value
      guard opened.pages >= 0, opened.pages <= 196 else { throw ServerServiceError.invalidResponse }
      let pages: [[IndexRecordWire]] = try await fetchPages(
        token: opened.token, pages: opened.pages, root: request.rootPath, owner: owner
      ) { try Task.checkCancellation() }
      for values in pages {
        records += try values.map {
          try Self.indexRecord(
            relativePath: $0.p, kind: $0.k, size: $0.s, modified: $0.m, root: root.rootPath,
            generation: request.indexGeneration)
        }
      }
      let reasons = Set(opened.limited)
      summary = FileSearchIndexSummary(
        indexedCount: records.count, skippedCount: opened.skipped, limitedCount: reasons.count,
        maxDepthVisited: opened.depth, elapsedMilliseconds: opened.elapsed, limitReasons: reasons)
      status = reasons.isEmpty ? .ready(summary) : .limited(summary)
      resultState = reasons.isEmpty ? .ready : .limited
      if opened.watching {
        feed = FileSearchIndexFeedToken(generation: opened.generation, cursor: opened.cursor)
      }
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
        summary: summary, resultState: resultState, executedOnMainThread: false),
      feed: feed)
  }

  /// Waits for the index's next changes after the token, up to the server's poll budget.
  public func indexChanges(
    rootPath: String, token: FileSearchIndexFeedToken, generation: FileSearchIndexGeneration
  ) async throws -> FileSearchIndexChange {
    struct Payload: Encodable, Sendable {
      let root: String
      let generation: String
      let cursor: UInt64
    }
    struct Reply: Decodable, Sendable {
      let reset: Bool
      let cursor: UInt64
      let upserts: [IndexRecordWire]
      let removes: [String]
      let limited: [FileSearchLimitReason]
    }
    let owner = try await identity()
    let reply = try await client.execute(
      method: "files.index.changes",
      payload: Payload(root: rootPath, generation: token.generation, cursor: token.cursor),
      identity: owner, timeout: UnixServerServiceTransport.maxTimeout, returning: Reply.self
    ).value
    if reply.reset { return .reset }
    let records = try reply.upserts.map {
      try Self.indexRecord(
        relativePath: $0.p, kind: $0.k, size: $0.s, modified: $0.m, root: rootPath,
        generation: generation)
    }
    return .delta(
      FileSearchDelta(upserts: records, removedRelativePaths: reply.removes),
      limited: Set(reply.limited), cursor: reply.cursor)
  }

  /// The server sends paths below the root, already clean, so a path normally needs no validation,
  /// which costs several path splits per record on a 50k index. An unclean one goes the validating way.
  static func indexRecord(
    relativePath: String, kind: String, size: Int, modified: Double?, root: String,
    generation: FileSearchIndexGeneration
  ) throws -> FileSearchRecord {
    let prefix = root == "/" ? "/" : root + "/"
    let absolutePath = prefix + relativePath
    let recordKind = entryKind(kind, path: relativePath)
    let byteSize = kind == "file" ? size : nil
    let modificationDate = modified.map { Date(timeIntervalSince1970: $0) }
    guard isCleanRelativePath(relativePath) else {
      return try FileSearchRecord(
        rootPath: root, absolutePath: absolutePath, kind: recordKind, byteSize: byteSize,
        modificationDate: modificationDate, generation: generation)
    }
    let basename =
      relativePath.lastIndex(of: "/").map { String(relativePath[relativePath.index(after: $0)...]) }
      ?? relativePath
    return FileSearchRecord(
      validatedRootPath: root, absolutePath: absolutePath, relativePath: relativePath,
      basename: basename, kind: recordKind, byteSize: byteSize, modificationDate: modificationDate,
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
