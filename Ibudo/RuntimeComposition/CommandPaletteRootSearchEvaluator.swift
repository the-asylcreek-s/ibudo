import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

struct CommandPaletteRootSearchSnapshot: Sendable {
  let query: RootSearchQuery
  let context: RootSearchContext
  let nonFileRows: [RootSearchRow]
  let usage: [ActionID: Int]
  let fileRoot: FileSearchRootIdentity?
  let fileRecords: [FileSearchRecord]
  var allowsViewerPaths = true
  var forwardedNvimPayload: [String: ActionPayload]?
  var separatelyRankedFiles: [RootSearchRow] = []
  /// The active palette scope's kinds; nil searches everything.
  var kinds: Set<RootSearchResultKind>?
}

struct CommandPaletteRootSearchEvaluation: Sendable {
  let sections: [RootSearchSection]
  let fileMilliseconds: Double
  let rankMilliseconds: Double
  let fileRecordCount: Int
}

struct CommandPaletteRootSearchEvaluator: Sendable {
  private let fileSearch = FileSearchQueryService()
  private let searchEngine = RootSearchEngine()

  static func rank(
    _ query: RootSearchQuery, rows: [RootSearchRow], usage: [ActionID: Int],
    context: RootSearchContext, limit: Int, separatelyRankedFiles: [RootSearchRow] = [],
    kinds: Set<RootSearchResultKind>? = nil
  ) async throws -> [RootSearchSection] {
    let task = Task.detached(priority: Task.currentPriority) {
      try Task.checkCancellation()
      return RootSearchEngine().search(
        query, rows: rows, usage: usage, context: context, limit: limit,
        separatelyRankedFiles: separatelyRankedFiles, kinds: kinds
      ).sections
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func evaluate(
    _ snapshot: CommandPaletteRootSearchSnapshot
  ) async throws -> CommandPaletteRootSearchEvaluation {
    try Task.checkCancellation()
    let clock = ContinuousClock()
    let fileStart = clock.now
    let fileRows = try await fileRows(snapshot)
    let fileMilliseconds = milliseconds(from: fileStart, to: clock.now)

    try Task.checkCancellation()
    let rankStart = clock.now
    let sections = searchEngine.search(
      snapshot.query,
      rows: snapshot.nonFileRows + fileRows,
      usage: snapshot.usage,
      context: snapshot.context,
      limit: 50, separatelyRankedFiles: snapshot.separatelyRankedFiles, kinds: snapshot.kinds
    ).sections
    let rankMilliseconds = milliseconds(from: rankStart, to: clock.now)
    try Task.checkCancellation()

    return CommandPaletteRootSearchEvaluation(
      sections: sections,
      fileMilliseconds: fileMilliseconds,
      rankMilliseconds: rankMilliseconds,
      fileRecordCount: snapshot.fileRecords.count
    )
  }

  func fileRows(
    _ snapshot: CommandPaletteRootSearchSnapshot
  ) async throws -> [RootSearchRow] {
    guard snapshot.kinds?.contains(.file) != false, let root = snapshot.fileRoot else { return [] }
    let query = FileSearchQuery(
      rawText: snapshot.query.rawValue, includeHidden: true, includeStaticNoise: true)
    // Include used files before truncation, even when alphabetical candidates fill the query limit.
    var records: [FileSearchRecord] = []
    for record in snapshot.fileRecords {
      try Task.checkCancellation()
      guard record.rootPath == root.rootPath, record.kind == .file,
        (snapshot.usage[FileSearchRootSearchSource.usageID(for: record)] ?? 0) > 0,
        snapshot.query.normalized.isEmpty
          || FileSearchPolicy.score(record: record, query: query) > 0
      else { continue }
      records.append(record)
    }
    if !snapshot.query.normalized.isEmpty {
      let result = try await fileSearch.query(
        records: snapshot.fileRecords, root: root, query: query,
        limit: FileSearchPolicy.defaultQueryLimit)
      let used = Set(records.map(\.id))
      records += result.results.map(\.record).filter { !used.contains($0.id) }
    }
    try Task.checkCancellation()
    let rows = FileSearchRootSearchSource(
      root: root, records: records, limit: records.count,
      allowsViewerPaths: snapshot.allowsViewerPaths, forwardedNvimPayload: snapshot.forwardedNvimPayload)
      .rows(context: snapshot.context)
    return RootSearchEngine().search(
      snapshot.query, rows: rows, usage: snapshot.usage, context: snapshot.context,
      limit: FileSearchPolicy.defaultQueryLimit
    ).sections.flatMap(\.rows)
  }

  private func milliseconds(
    from start: ContinuousClock.Instant,
    to end: ContinuousClock.Instant
  ) -> Double {
    let components = start.duration(to: end).components
    return Double(components.seconds) * 1_000
      + Double(components.attoseconds) / 1_000_000_000_000_000
  }
}
