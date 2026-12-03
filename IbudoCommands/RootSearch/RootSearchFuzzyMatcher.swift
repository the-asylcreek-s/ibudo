import Foundation
import IbudoCore

public enum RootSearchFuzzy {
  public static func score(query: String, row: RootSearchRow) -> Int? {
    match(query: query, row: row)?.score
  }

  public static func match(query: String, row: RootSearchRow) -> RootSearchMatch? {
    let title = row.searchableTitle
    let action = row.searchableActionID
    if title == query {
      return RootSearchMatch(
        score: 1_000, ranges: [RootSearchMatchRange(location: 0, length: row.title.count)])
    }
    if title.hasPrefix(query) {
      return RootSearchMatch(
        score: 900, ranges: [RootSearchMatchRange(location: 0, length: query.count)])
    }
    if action == query {
      return RootSearchMatch(score: 980, ranges: [])
    }
    if action.hasPrefix(query) {
      return RootSearchMatch(score: 950, ranges: [])
    }
    if row.searchableHaystack.contains(query) {
      return RootSearchMatch(score: 700, ranges: titleRanges(query: query, title: title))
    }
    // Shorter queries would rank whole groups above title subsequences such as `co` → Close Pane.
    if query.count >= 3, row.searchableGroups.contains(where: { $0.hasPrefix(query) }) {
      return RootSearchMatch(score: 600, ranges: [])
    }
    if isSubsequence(query, of: title) || acronym(title).hasPrefix(query) {
      return RootSearchMatch(score: 500, ranges: titleSubsequenceRanges(query: query, title: title))
    }
    // Shared ID prefixes such as `workspace_tab.` make loose subsequences common.
    if isSubsequence(query, of: action) {
      return RootSearchMatch(score: 400, ranges: [])
    }
    return nil
  }

  private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
    var index = needle.startIndex
    for character in haystack where index < needle.endIndex && character == needle[index] {
      index = needle.index(after: index)
    }
    return index == needle.endIndex
  }

  private static func acronym(_ text: String) -> String {
    text
      .split { !$0.isLetter && !$0.isNumber }
      .compactMap(\.first)
      .map(String.init)
      .joined()
      .lowercased()
  }

  private static func titleRanges(query: String, title: String) -> [RootSearchMatchRange] {
    guard let range = title.range(of: query) else {
      return []
    }
    return [
      RootSearchMatchRange(
        location: title.distance(from: title.startIndex, to: range.lowerBound),
        length: query.count
      )
    ]
  }

  private static func titleSubsequenceRanges(query: String, title: String) -> [RootSearchMatchRange]
  {
    var ranges: [RootSearchMatchRange] = []
    var queryIndex = query.startIndex
    for (offset, character) in title.enumerated() where queryIndex < query.endIndex {
      if character == query[queryIndex] {
        ranges.append(RootSearchMatchRange(location: offset, length: 1))
        queryIndex = query.index(after: queryIndex)
      }
    }
    return queryIndex == query.endIndex ? ranges : []
  }
}

public struct RootSearchMatch: Equatable, Sendable {
  public let score: Int
  public let ranges: [RootSearchMatchRange]

  public init(score: Int, ranges: [RootSearchMatchRange]) {
    self.score = score
    self.ranges = ranges
  }
}
