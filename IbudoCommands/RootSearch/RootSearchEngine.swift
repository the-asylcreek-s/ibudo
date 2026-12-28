import Foundation
import IbudoCore

public struct RootSearchEngine: Sendable {
  private static let recentSectionLimit = 5
  /// Just below the matcher's weakest command score (500), so in plain ⌘K panes follow every
  /// matching command.
  private static let rootPaneScoreLimit = 499

  public init() {}

  public func search(
    _ query: RootSearchQuery,
    rows: [RootSearchRow],
    usage: [ActionID: Int],
    context: RootSearchContext,
    limit: Int,
    separatelyRankedFiles: [RootSearchRow] = [],
    scope: PaletteScope? = nil
  ) -> RootSearchResult {
    guard limit > 0 else {
      return RootSearchResult(sections: [])
    }

    let normalizedQuery = query.normalized
    // A palette scope ranks only its own rows, so other rows cannot crowd out the limit.
    // Indexed files live in the Files scope; mixed into the root list they outrank commands on any
    // name match. Open nvim buffers stay, they are not index results.
    // Open panes would crowd the empty list, so only a query reaches them.
    let rows = Self.mergingDuplicateBuffers(
      scope.map { scope in rows.filter(scope.accepts) }
        ?? rows.filter {
          !Self.isIndexedFileRow($0) && ($0.kind != .pane || !normalizedQuery.isEmpty)
        },
      matching: normalizedQuery, separatelyRankedFiles: scope == nil ? [] : separatelyRankedFiles)
    let activeSurfaceContexts = currentSurfaceContexts(from: context)
    guard !normalizedQuery.isEmpty else {
      return RootSearchResult(
        sections: emptyQuerySections(
          rows: rows,
          usage: usage,
          activeSurfaceContexts: activeSurfaceContexts,
          isScoped: scope != nil,
          limit: limit))
    }

    let matches = topMatches(rows: rows, limit: limit) { row in
      guard let match = RootSearchFuzzy.match(query: normalizedQuery, row: row) else {
        return nil
      }
      let boostedScore =
        match.score + contextBoost(row: row, activeSurfaceContexts: activeSurfaceContexts)
      let score =
        scope == nil && row.kind == .pane
        ? min(match.score, Self.rootPaneScoreLimit) : match.score
      return RankedMatch(
        row: row, score: score, usage: usage[row.usageID] ?? 0, rowScore: boostedScore,
        ranges: match.ranges)
    }.map { row in
      row.scored(
        row.score, matchedRanges: row.matchedRanges,
        subtitleRanges: RootSearchFuzzy.subtitleRanges(query: normalizedQuery, row: row))
    }

    return RootSearchResult(
      sections: matches.isEmpty ? [] : [RootSearchSection(title: "Results", rows: Array(matches))])
  }

  private static func mergingDuplicateBuffers(
    _ rows: [RootSearchRow], matching query: String, separatelyRankedFiles: [RootSearchRow]
  ) -> [RootSearchRow] {
    guard rows.contains(where: isBufferRow) else { return rows }

    // A buffer and the indexed row of its file share an ID; the indexed row has the file actions.
    let indexedIDs = Set(
      rows.filter { row in
        isIndexedFileRow(row) && (query.isEmpty || RootSearchFuzzy.match(query: query, row: row) != nil)
      }.map(\.id))
    // A separately ranked row takes the buffer's place, so the open file keeps its section.
    let separateRows = Dictionary(separatelyRankedFiles.map { ($0.id, $0) }) { first, _ in first }
    return rows.compactMap { row in
      guard isBufferRow(row) else { return row }
      return indexedIDs.contains(row.id) ? nil : separateRows[row.id] ?? row
    }
  }

  private static func isBufferRow(_ row: RootSearchRow) -> Bool {
    row.primaryAction.actionID == RemoteToolActions.openNvim && !isIndexedFileRow(row)
  }

  public static func isIndexedFileRow(_ row: RootSearchRow) -> Bool {
    fileResultPath(row) != nil
  }

  private static func fileResultPath(_ row: RootSearchRow) -> String? {
    let preview = row.secondaryActions.first { $0.actionID == "file_preview.open" }
    guard row.kind == .file,
      case .string(let path) = row.primaryAction.payload?["path"] ?? preview?.payload?["path"],
      path.hasPrefix("/")
    else { return nil }
    return path
  }

  private func emptyQuerySections(
    rows: [RootSearchRow],
    usage: [ActionID: Int],
    activeSurfaceContexts: Set<ActionContext>,
    isScoped: Bool,
    limit: Int
  ) -> [RootSearchSection] {
    var remaining = max(limit, 0)
    guard remaining > 0 else {
      return []
    }

    var sections: [RootSearchSection] = []
    let recentRowsArray = topMatches(
      rows: rows,
      limit: min(remaining, Self.recentSectionLimit)
    ) { row in
      guard let score = usage[row.usageID], score > 0 else {
        return nil
      }
      return RankedMatch(row: row, score: score, usage: 0, rowScore: 0, ranges: [])
    }
    let recentRowIDs = Set(recentRowsArray.map(\.id))

    if !recentRowsArray.isEmpty {
      sections.append(RootSearchSection(title: "Recent", rows: recentRowsArray))
      remaining -= recentRowsArray.count
    }

    if isScoped {
      // The user already picked the source, so surface and category grouping would only split it.
      let scopedRows = rows.lazy.filter { !recentRowIDs.contains($0.id) }.prefix(remaining)
      if !scopedRows.isEmpty {
        sections.append(RootSearchSection(title: "Results", rows: Array(scopedRows)))
      }
      return sections
    }

    var currentSurfaceRows: [RootSearchRow] = []
    var categoryRows: [String: [RootSearchRow]] = [:]
    var orderedCategories: [String] = []
    for row in rows where !recentRowIDs.contains(row.id) {
      if isCurrentSurface(row: row, activeSurfaceContexts: activeSurfaceContexts) {
        if currentSurfaceRows.count < remaining {
          currentSurfaceRows.append(row)
        }
        continue
      }
      if categoryRows[row.category] == nil {
        categoryRows[row.category] = []
        orderedCategories.append(row.category)
      }
      if categoryRows[row.category, default: []].count < remaining {
        categoryRows[row.category, default: []].append(row)
      }
    }

    if !currentSurfaceRows.isEmpty {
      sections.append(RootSearchSection(title: "Pane", rows: currentSurfaceRows))
      remaining -= currentSurfaceRows.count
    }

    for category in orderedCategories {
      guard remaining > 0 else {
        break
      }
      let rows = Array(categoryRows[category, default: []].prefix(remaining))
      if !rows.isEmpty {
        sections.append(RootSearchSection(title: category, rows: rows))
        remaining -= rows.count
      }
    }

    return sections
  }

  /// A candidate's integer ranking keys, with the scored row built only if it makes the cut.
  private struct RankedMatch {
    let row: RootSearchRow
    let score: Int
    let usage: Int
    let rowScore: Int
    let ranges: [RootSearchMatchRange]
  }

  private func topMatches(
    rows: [RootSearchRow],
    limit: Int,
    match: (RootSearchRow) -> RankedMatch?
  ) -> [RootSearchRow] {
    guard limit > 0 else {
      return []
    }

    var selected: [RankedMatch] = []
    selected.reserveCapacity(limit)
    // The worst kept match only changes when it is replaced, so it is not searched for per candidate.
    var worstIndex = 0

    for row in rows {
      guard let candidate = match(row) else {
        continue
      }
      guard selected.count == limit else {
        selected.append(candidate)
        if selected.count == limit { worstIndex = worstMatchIndex(in: selected) }
        continue
      }
      let worst = selected[worstIndex]
      // Integer keys decide most candidates; titles are compared only on a full tie.
      if candidate.score != worst.score {
        guard candidate.score > worst.score else { continue }
      } else if candidate.usage != worst.usage {
        guard candidate.usage > worst.usage else { continue }
      } else if candidate.rowScore != worst.rowScore {
        guard candidate.rowScore > worst.rowScore else { continue }
      } else if !ranksBefore(candidate, worst) {
        continue
      }
      selected[worstIndex] = candidate
      worstIndex = worstMatchIndex(in: selected)
    }

    return selected.sorted(by: ranksBefore).map { $0.row.scored($0.rowScore, matchedRanges: $0.ranges) }
  }

  private func worstMatchIndex(in matches: [RankedMatch]) -> Int {
    var worstIndex = 0
    for index in matches.indices.dropFirst() where ranksBefore(matches[worstIndex], matches[index]) {
      worstIndex = index
    }
    return worstIndex
  }

  private func ranksBefore(_ left: RankedMatch, _ right: RankedMatch) -> Bool {
    if left.score != right.score {
      return left.score > right.score
    }
    if left.usage != right.usage {
      return left.usage > right.usage
    }
    if left.rowScore != right.rowScore {
      return left.rowScore > right.rowScore
    }
    let titleOrder = left.row.title.localizedStandardCompare(right.row.title)
    if titleOrder != .orderedSame {
      return titleOrder == .orderedAscending
    }
    let categoryOrder = left.row.category.localizedStandardCompare(right.row.category)
    if categoryOrder != .orderedSame {
      return categoryOrder == .orderedAscending
    }
    let leftAction = left.row.actionID?.rawValue ?? left.row.id
    let rightAction = right.row.actionID?.rawValue ?? right.row.id
    return leftAction.localizedStandardCompare(rightAction) == .orderedAscending
  }

  private func contextBoost(row: RootSearchRow, activeSurfaceContexts: Set<ActionContext>) -> Int {
    isCurrentSurface(row: row, activeSurfaceContexts: activeSurfaceContexts) ? 25 : 0
  }

  private func isCurrentSurface(row: RootSearchRow, activeSurfaceContexts: Set<ActionContext>)
    -> Bool
  {
    activeSurfaceContexts.contains(row.context)
  }

  private func currentSurfaceContexts(from context: RootSearchContext) -> Set<ActionContext> {
    Set(
      context.activeContexts.filter {
        $0 != .workspace && $0 != .workspaceTab
      })
  }
}
