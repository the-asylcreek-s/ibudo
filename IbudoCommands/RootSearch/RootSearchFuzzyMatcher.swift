import Foundation
import IbudoCore

public enum RootSearchFuzzy {
  public static func score(query: String, row: RootSearchRow) -> Int? {
    match(query: query, row: row)?.score
  }

  /// The whole query first, so anything that matched as one phrase keeps its score; a query that
  /// matched nothing is then tried word by word.
  public static func match(query: String, row: RootSearchRow) -> RootSearchMatch? {
    matchPhrase(query: query, row: row) ?? matchWords(query: query, row: row)
  }

  /// Every word must match on its own; one that matches in the title counts a little more.
  private static func matchWords(query: String, row: RootSearchRow) -> RootSearchMatch? {
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count >= 2 }
    guard query.contains(where: \.isWhitespace), let first = words.first else { return nil }
    guard words.count > 1 else { return matchPhrase(query: first, row: row) }
    var total = 0
    var ranges: [RootSearchMatchRange] = []
    for word in words {
      guard let match = matchPhrase(query: word, row: row) else { return nil }
      total += match.score + (row.searchableTitle.contains(word) ? titleWordBonus : 0)
      ranges += match.ranges
    }
    return RootSearchMatch(score: total / words.count, ranges: mergedRanges(ranges))
  }

  private static let titleWordBonus = 50

  /// Matches only what the row shows, plus its keywords; its action ID counts only when typed as one.
  private static func matchPhrase(query: String, row: RootSearchRow) -> RootSearchMatch? {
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
    // A dot means an ID is being typed, as pasted from the keymap; without it, `git` would rank
    // every `git.` command above titles that start with Git.
    if query.contains("."), action.hasPrefix(query) {
      return RootSearchMatch(score: 950, ranges: [])
    }
    if row.searchableHaystack.contains(query) {
      return RootSearchMatch(score: 700, ranges: titleRanges(query: query, title: title))
    }
    // Shorter queries would rank whole groups above title subsequences such as `co` → Close Pane.
    if query.count >= 3, row.searchableGroups.contains(where: { $0.hasPrefix(query) }) {
      return RootSearchMatch(score: 600, ranges: [])
    }
    if let positions = wordStartPositions(query: Array(query), title: title) {
      // Every letter starting a word (`tgs` → Toggle Git Sidebar) beats runs inside a word
      // (`tgs` → To·g·gle Files Sidebar).
      let characters = Array(title)
      let isAcronym = positions.allSatisfy { $0 == 0 || !isWordCharacter(characters[$0 - 1]) }
      return RootSearchMatch(
        score: isAcronym ? 550 : 500,
        ranges: mergedRanges(positions.map { RootSearchMatchRange(location: $0, length: 1) }))
    }
    // Only file rows have a path subtitle; command subtitles are labels, not text to spell out.
    // A space in the path could spell a multi-word query, which is scored by its words instead.
    if row.kind == .file, !query.contains(where: \.isWhitespace),
      let path = row.searchableSubtitle, isSubsequence(query, of: path)
    {
      return RootSearchMatch(score: 300, ranges: [])
    }
    return nil
  }

  private static func mergedRanges(_ ranges: [RootSearchMatchRange]) -> [RootSearchMatchRange] {
    var merged: [RootSearchMatchRange] = []
    for range in ranges.sorted(by: { $0.location < $1.location }) {
      guard let last = merged.last, range.location <= last.location + last.length else {
        merged.append(range)
        continue
      }
      let end = max(last.location + last.length, range.location + range.length)
      merged[merged.count - 1] = RootSearchMatchRange(location: last.location, length: end - last.location)
    }
    return merged
  }

  /// Where the query lands in the row's subtitle. Computed for shown rows only, after ranking:
  /// each word highlights its first contiguous occurrence, or for a file path its characters in order.
  public static func subtitleRanges(query: String, row: RootSearchRow) -> [RootSearchMatchRange] {
    guard let subtitle = row.subtitle?.lowercased() else { return [] }
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count >= 2 }
    let needles = words.isEmpty ? [query] : words
    var ranges: [RootSearchMatchRange] = []
    for needle in needles where !needle.isEmpty {
      if let found = subtitle.range(of: needle) {
        ranges.append(
          RootSearchMatchRange(
            location: subtitle.distance(from: subtitle.startIndex, to: found.lowerBound),
            length: needle.count))
      } else if row.kind == .file {
        ranges += subsequenceRanges(query: needle, in: subtitle)
      }
    }
    return mergedRanges(ranges)
  }

  private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
    var index = needle.startIndex
    for character in haystack where index < needle.endIndex && character == needle[index] {
      index = needle.index(after: index)
    }
    return index == needle.endIndex
  }

  private static func isSubsequence(_ needle: [Character], of haystack: String) -> Bool {
    var index = 0
    for character in haystack where index < needle.count && character == needle[index] { index += 1 }
    return index == needle.count
  }

  /// Title letters in order, in runs that each start a later word: `tgs` and `togsid` find
  /// Toggle Git Sidebar, `co` finds Close Pane. A run that starts mid-word, as `git` would in
  /// "ri·g·ht spl·it", does not count. Returns the matched character offsets.
  private static func wordStartPositions(query: [Character], title: String) -> [Int]? {
    // Word-start runs are a subsequence of the title, so most rows are rejected without splitting it.
    guard isSubsequence(query, of: title) else { return nil }
    var words: [(start: Int, characters: [Character])] = []
    for (offset, character) in title.enumerated() {
      guard isWordCharacter(character) else { continue }
      if let last = words.last, last.start + last.characters.count == offset {
        words[words.count - 1].characters.append(character)
      } else {
        words.append((offset, [character]))
      }
    }
    // A (query index, first word) pair that failed once always fails, so it is never searched again.
    var failed: Set<Int> = []
    func match(from queryIndex: Int, word firstWord: Int) -> [Int]? {
      guard queryIndex < query.count else { return [] }
      let memo = queryIndex * (words.count + 1) + firstWord
      if failed.contains(memo) { return nil }
      for wordIndex in firstWord..<words.count
      where words[wordIndex].characters.first == query[queryIndex] {
        let word = words[wordIndex]
        // Every run this word can take: its first letter, then letters in order. Shorter runs are
        // tried first, so the next letter prefers to start a word (`tgs` → T·oggle G·it S·idebar).
        var next = queryIndex + 1
        var positions = [word.start]
        var runs = [(next: next, positions: positions)]
        for (offset, character) in word.characters.enumerated().dropFirst()
        where next < query.count && character == query[next] {
          positions.append(word.start + offset)
          next += 1
          runs.append((next, positions))
        }
        for run in runs {
          if let rest = match(from: run.next, word: wordIndex + 1) { return run.positions + rest }
        }
      }
      failed.insert(memo)
      return nil
    }
    return match(from: 0, word: 0)
  }

  private static func isWordCharacter(_ character: Character) -> Bool {
    character.isLetter || character.isNumber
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

  private static func subsequenceRanges(query: String, in text: String) -> [RootSearchMatchRange] {
    var ranges: [RootSearchMatchRange] = []
    var queryIndex = query.startIndex
    for (offset, character) in text.enumerated() where queryIndex < query.endIndex {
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
