import Foundation
import IbudoCore

public struct RootSearchEngine: Sendable {
  private static let recentSectionLimit = 3

  public init() {}

  public func search(
    _ query: RootSearchQuery,
    rows: [RootSearchRow],
    usage: [ActionID: Int],
    context: RootSearchContext,
    limit: Int
  ) -> RootSearchResult {
    guard limit > 0 else {
      return RootSearchResult(sections: [])
    }

    let normalizedQuery = query.normalized
    let activeSurfaceContexts = currentSurfaceContexts(from: context)
    guard !normalizedQuery.isEmpty else {
      return RootSearchResult(
        sections: emptyQuerySections(
          rows: rows,
          usage: usage,
          activeSurfaceContexts: activeSurfaceContexts,
          limit: limit))
    }

    let matches = topMatches(rows: rows, limit: limit) { row in
      guard row.matchesQueryPolicy(normalizedQuery) else { return nil }
      guard let match = RootSearchFuzzy.match(query: normalizedQuery, row: row) else {
        return nil
      }
      let boostedScore =
        match.score + contextBoost(row: row, activeSurfaceContexts: activeSurfaceContexts)
        + min(usage[row.actionID ?? ActionID("")] ?? 0, 50)
      return (row.scored(boostedScore, matchedRanges: match.ranges), boostedScore)
    }.map(\.row)

    return RootSearchResult(
      sections: matches.isEmpty ? [] : [RootSearchSection(title: "Results", rows: Array(matches))])
  }

  private func emptyQuerySections(
    rows: [RootSearchRow],
    usage: [ActionID: Int],
    activeSurfaceContexts: Set<ActionContext>,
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
      guard let actionID = row.actionID, let score = usage[actionID] else {
        return nil
      }
      return (row, score)
    }.map(\.row)
    let recentRowIDs = Set(recentRowsArray.map(\.id))

    if !recentRowsArray.isEmpty {
      sections.append(RootSearchSection(title: "Recent", rows: recentRowsArray))
      remaining -= recentRowsArray.count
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
      sections.append(RootSearchSection(title: "Current Surface", rows: currentSurfaceRows))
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

  private func topMatches<Row>(
    rows: [Row],
    limit: Int,
    match: (Row) -> (row: RootSearchRow, score: Int)?
  ) -> [(row: RootSearchRow, score: Int)] {
    guard limit > 0 else {
      return []
    }

    var selected: [(row: RootSearchRow, score: Int)] = []
    selected.reserveCapacity(limit)

    for row in rows {
      guard let candidate = match(row) else {
        continue
      }
      guard selected.count == limit else {
        selected.append(candidate)
        continue
      }
      guard let worstIndex = worstMatchIndex(in: selected),
        ranksBefore(candidate, selected[worstIndex])
      else {
        continue
      }
      selected[worstIndex] = candidate
    }

    return selected.sorted(by: ranksBefore)
  }

  private func worstMatchIndex(in matches: [(row: RootSearchRow, score: Int)]) -> Int? {
    guard var worstIndex = matches.indices.first else {
      return nil
    }
    for index in matches.indices.dropFirst() where ranksBefore(matches[worstIndex], matches[index])
    {
      worstIndex = index
    }
    return worstIndex
  }

  private func ranksBefore(
    _ left: (row: RootSearchRow, score: Int),
    _ right: (row: RootSearchRow, score: Int)
  ) -> Bool {
    if left.score != right.score {
      return left.score > right.score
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

extension RootSearchRow {
  fileprivate func matchesQueryPolicy(_ normalizedQuery: String) -> Bool {
    switch queryPolicy {
    case .fuzzy:
      return true
    case .sshProfile(let projection, let effectivePort, let actionVocabulary):
      return SSHProfileMatching.matches(projection, query: normalizedQuery)
        || String(effectivePort).contains(normalizedQuery)
        || actionVocabulary.contains(normalizedQuery)
    }
  }
}
