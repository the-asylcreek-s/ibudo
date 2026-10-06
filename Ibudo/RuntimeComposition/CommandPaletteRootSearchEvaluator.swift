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
      limit: 50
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

  private func fileRows(
    _ snapshot: CommandPaletteRootSearchSnapshot
  ) async throws -> [RootSearchRow] {
    guard !snapshot.query.normalized.isEmpty, let root = snapshot.fileRoot else {
      return []
    }
    let result = try await fileSearch.query(
      records: snapshot.fileRecords,
      root: root,
      query: FileSearchQuery(
        rawText: snapshot.query.rawValue,
        includeHidden: true,
        includeStaticNoise: true
      ),
      limit: FileSearchPolicy.defaultQueryLimit
    )
    try Task.checkCancellation()
    return FileSearchRootSearchSource(root: root, records: result.results.map(\.record))
      .rows(context: snapshot.context)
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
