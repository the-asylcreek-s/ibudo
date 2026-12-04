import Foundation

public struct FileSearchScannerBudget: Sendable, Codable, Equatable, Hashable {
  public let maxRecordCount: Int
  public let maxDepthBelowRoot: Int
  public let maxElapsedMilliseconds: Int

  public init(
    maxRecordCount: Int = FileSearchPolicy.defaultScannerRecordLimit,
    maxDepthBelowRoot: Int = FileSearchPolicy.defaultScannerDepthLimit,
    maxElapsedMilliseconds: Int = FileSearchPolicy.defaultScannerElapsedMilliseconds
  ) {
    self.maxRecordCount = max(1, maxRecordCount)
    self.maxDepthBelowRoot = max(0, maxDepthBelowRoot)
    self.maxElapsedMilliseconds = max(1, maxElapsedMilliseconds)
  }
}

public struct FileSearchRankSignals: Sendable, Codable, Equatable, Hashable {
  public let exactBasenameMatch: Bool
  public let relativePathPrefixMatch: Bool
  public let wordPrefixMatch: Bool
  public let fuzzyPathMatch: Bool

  public init(
    exactBasenameMatch: Bool,
    relativePathPrefixMatch: Bool,
    wordPrefixMatch: Bool,
    fuzzyPathMatch: Bool
  ) {
    self.exactBasenameMatch = exactBasenameMatch
    self.relativePathPrefixMatch = relativePathPrefixMatch
    self.wordPrefixMatch = wordPrefixMatch
    self.fuzzyPathMatch = fuzzyPathMatch
  }
}

public enum FileSearchPolicy {
  public static let defaultQueryLimit = 200
  public static let defaultScannerRecordLimit = 50_000
  public static let defaultScannerDepthLimit = 32
  public static let defaultScannerElapsedMilliseconds = 5_000

  public static func clampedQueryLimit(_ limit: Int) -> Int {
    guard limit > 0 else {
      return defaultQueryLimit
    }

    return min(limit, defaultQueryLimit)
  }

  public static func normalizedPathText(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
      .lowercased()
  }

  public static func normalizedRecordIdentityPath(_ relativePath: String) -> String {
    relativePath.precomposedStringWithCanonicalMapping
  }

  public static func normalizedQueryWords(_ text: String) -> [String] {
    normalizedWordTokens(text)
  }

  public static func visibleRecords(
    _ records: [FileSearchRecord],
    query: FileSearchQuery
  ) -> [FileSearchRecord] {
    records.filter { record in
      (query.includeHidden || !record.isHidden)
        && (query.includeStaticNoise || !record.isStaticNoise)
    }
  }

  public static func isHiddenRelativePath(_ relativePath: String) -> Bool {
    pathComponents(in: relativePath).contains { FileTreePolicy.isHiddenDotfile($0) }
  }

  public static func isStaticNoiseRelativePath(_ relativePath: String) -> Bool {
    pathComponents(in: relativePath).contains { FileTreePolicy.isStaticNoiseName($0) }
  }

  public static func rankSignals(
    record: FileSearchRecord,
    query: FileSearchQuery
  ) -> FileSearchRankSignals {
    rankSignals(record: record, queryText: query.normalizedText)
  }

  private static func rankSignals(
    record: FileSearchRecord,
    queryText: String
  ) -> FileSearchRankSignals {
    let pathWords = normalizedQueryWords(record.relativePath)

    return FileSearchRankSignals(
      exactBasenameMatch: !queryText.isEmpty && record.normalizedName == queryText,
      relativePathPrefixMatch: !queryText.isEmpty
        && record.normalizedRelativePath.hasPrefix(queryText),
      wordPrefixMatch: !queryText.isEmpty
        && pathWords.contains { $0.hasPrefix(queryText) },
      fuzzyPathMatch: !queryText.isEmpty
        && isSubsequence(queryText, of: record.normalizedRelativePath)
    )
  }

  /// The better of the whole query and its words. Every word of two or more characters must match
  /// somewhere in the path, and the words score their average; a path with a space can spell the
  /// whole query loosely, which must not hide a stronger word match.
  public static func score(record: FileSearchRecord, query: FileSearchQuery) -> Int {
    let phrase = score(record: record, queryText: query.normalizedText)
    let words = query.normalizedText.split(whereSeparator: \.isWhitespace)
      .map(String.init).filter { $0.count >= 2 }
    let scores = words.map { score(record: record, queryText: $0) }
    guard !scores.isEmpty, !scores.contains(0) else { return phrase }
    return max(phrase, scores.reduce(0, +) / scores.count)
  }

  private static func score(record: FileSearchRecord, queryText: String) -> Int {
    let signals = rankSignals(record: record, queryText: queryText)
    var score = 0

    if signals.exactBasenameMatch {
      score += 1_000
    }

    if signals.relativePathPrefixMatch {
      score += 600
    }

    if signals.wordPrefixMatch {
      score += 300
    }

    if signals.fuzzyPathMatch {
      score += 100
    }

    return score
  }

  public static func isStale(
    resultFor identity: FileSearchRequestIdentity,
    current: FileSearchRequestIdentity
  ) -> Bool {
    !current.accepts(resultFor: identity)
  }

  private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
    var searchStart = haystack.startIndex

    for character in needle {
      guard let match = haystack[searchStart...].firstIndex(of: character) else {
        return false
      }

      searchStart = haystack.index(after: match)
    }

    return true
  }

  private static func normalizedWordTokens(_ text: String) -> [String] {
    var tokens: [String] = []
    var current = ""

    for character in text {
      guard character.isLetter || character.isNumber else {
        appendToken(&current, to: &tokens)
        continue
      }

      if shouldStartNewToken(before: character, current: current) {
        appendToken(&current, to: &tokens)
      }

      current.append(character)
    }

    appendToken(&current, to: &tokens)

    return tokens
  }

  private static func shouldStartNewToken(before character: Character, current: String) -> Bool {
    guard character.isUppercase, let previous = current.last else {
      return false
    }

    return previous.isLowercase || previous.isNumber
  }

  private static func appendToken(_ token: inout String, to tokens: inout [String]) {
    let normalized = normalizedPathText(token)

    if !normalized.isEmpty {
      tokens.append(normalized)
    }

    token.removeAll(keepingCapacity: true)
  }

  private static func pathComponents(in relativePath: String) -> [String] {
    relativePath.split(separator: "/").map(String.init)
  }
}
