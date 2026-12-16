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
  /// The mirror to rank files in; the palette never holds the path list.
  let fileMirror: FileSearchMirror?
  var fileRecordCount = 0
  var allowsViewerPaths = true
  var forwardedNvimPayload: [String: ActionPayload]?
  var separatelyRankedFiles: [RootSearchRow] = []
  /// The active palette scope; nil searches everything.
  var scope: PaletteScope?
  /// `CommandPaletteOwner.usageOwner`: file usage in `usage` is keyed under it.
  var usageOwner: String?
}

struct CommandPaletteRootSearchEvaluation: Sendable {
  let sections: [RootSearchSection]
  let fileMilliseconds: Double
  let rankMilliseconds: Double
  let fileRecordCount: Int
}

struct CommandPaletteRootSearchEvaluator: Sendable {
  private let searchEngine = RootSearchEngine()

  static func rank(
    _ query: RootSearchQuery, rows: [RootSearchRow], usage: [ActionID: Int],
    context: RootSearchContext, limit: Int, separatelyRankedFiles: [RootSearchRow] = [],
    scope: PaletteScope? = nil
  ) async throws -> [RootSearchSection] {
    let task = Task.detached(priority: Task.currentPriority) {
      try Task.checkCancellation()
      return RootSearchEngine().search(
        query, rows: rows, usage: usage, context: context, limit: limit,
        separatelyRankedFiles: separatelyRankedFiles, scope: scope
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
      limit: 50, separatelyRankedFiles: snapshot.separatelyRankedFiles, scope: snapshot.scope
    ).sections
    let rankMilliseconds = milliseconds(from: rankStart, to: clock.now)
    try Task.checkCancellation()

    return CommandPaletteRootSearchEvaluation(
      sections: sections,
      fileMilliseconds: fileMilliseconds,
      rankMilliseconds: rankMilliseconds,
      fileRecordCount: snapshot.fileRecordCount
    )
  }

  func fileRows(
    _ snapshot: CommandPaletteRootSearchSnapshot
  ) async throws -> [RootSearchRow] {
    guard snapshot.scope?.kinds.contains(.file) == true, let root = snapshot.fileRoot,
      let mirror = snapshot.fileMirror
    else { return [] }
    // The mirror holds every record; these flags keep hidden files and static noise out of the results.
    let query = FileSearchQuery(
      rawText: snapshot.query.rawValue, includeHidden: false, includeStaticNoise: false)
    let preparedQuery = FileSearchPolicy.PreparedQuery(query)
    // Include used files before truncation, even when alphabetical candidates fill the query limit.
    var records: [FileSearchRecord] = []
    // Usage is small and the index is huge, so look up the used paths instead of building an ID per record.
    let usedPaths = Self.usedFileRelativePaths(
      snapshot.usage, rootPath: root.rootPath, owner: snapshot.usageOwner)
    for record in try await mirror.searchableFiles(atRelativePaths: usedPaths) {
      let usageID = RootSearchRow.scopedUsageID(
        FileSearchRootSearchSource.usageID(for: record), toOwner: snapshot.usageOwner)
      guard record.rootPath == root.rootPath, (snapshot.usage[usageID] ?? 0) > 0,
        snapshot.query.normalized.isEmpty
          || FileSearchPolicy.score(record: record, prepared: preparedQuery) > 0
      else { continue }
      records.append(record)
    }
    if !snapshot.query.normalized.isEmpty {
      let result = try await mirror.query(
        query, limit: FileSearchPolicy.defaultQueryLimit, filesOnly: true)
      let used = Set(records.map(\.id))
      records += result.results.map(\.record).filter { !used.contains($0.id) }
    }
    try Task.checkCancellation()
    // Unranked: every caller ranks these together with the other rows.
    return FileSearchRootSearchSource(
      root: root, records: records, limit: records.count,
      allowsViewerPaths: snapshot.allowsViewerPaths, forwardedNvimPayload: snapshot.forwardedNvimPayload)
      .rows(context: snapshot.context).scopingUsage(toOwner: snapshot.usageOwner)
  }

  /// Relative paths of used files under `rootPath`, read from the length-prefixed usage IDs.
  /// A hit is still confirmed against the exact ID, so a malformed entry can only be skipped.
  static func usedFileRelativePaths(
    _ usage: [ActionID: Int], rootPath: String, owner: String? = nil
  ) -> Set<String> {
    var paths: Set<String> = []
    for (id, score) in usage where score > 0 {
      var unscoped = id
      if let owner {
        guard let inner = RootSearchRow.unscopedUsageID(id, fromOwner: owner) else { continue }
        unscoped = inner
      }
      let components = itemUsageComponents(unscoped.rawValue)
      if components.count == 3, components[0] == "file", components[1] == rootPath { paths.insert(components[2]) }
    }
    return paths
  }

  private static func itemUsageComponents(_ raw: String) -> [String] {
    let prefix = "palette-item:"
    guard raw.hasPrefix(prefix) else { return [] }
    let bytes = Array(raw.utf8.dropFirst(prefix.utf8.count))
    var components: [String] = []
    var index = 0
    while index < bytes.count {
      var length = 0
      while index < bytes.count, bytes[index] != UInt8(ascii: ":") {
        guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) else { return [] }
        length = length * 10 + Int(bytes[index] - UInt8(ascii: "0"))
        index += 1
      }
      index += 1
      guard index + length <= bytes.count,
        let component = String(bytes: bytes[index..<index + length], encoding: .utf8) else { return [] }
      components.append(component)
      index += length
    }
    return components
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
