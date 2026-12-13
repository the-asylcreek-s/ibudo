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

/// The best `limit` elements of a stream, best first, without sorting every candidate.
public struct FileSearchBoundedSelection<Element> {
  public private(set) var elements: [Element] = []
  private let limit: Int
  private let isBetter: (Element, Element) -> Bool

  /// `isBetter` must be a strict weak ordering; elements that tie keep their arrival order.
  public init(limit: Int, isBetter: @escaping (Element, Element) -> Bool) {
    self.limit = max(1, limit)
    self.isBetter = isBetter
    elements.reserveCapacity(self.limit + 1)
  }

  public mutating func insert(_ element: Element) {
    if elements.count == limit, let worst = elements.last, !isBetter(element, worst) {
      return
    }
    var low = 0
    var high = elements.count
    while low < high {
      let middle = (low + high) / 2
      if isBetter(element, elements[middle]) {
        high = middle
      } else {
        low = middle + 1
      }
    }
    elements.insert(element, at: low)
    if elements.count > limit {
      elements.removeLast()
    }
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
    // ICU folding costs ~10 µs per call and most paths are ASCII, where it equals trimming and lowercasing.
    if let ascii = normalizedASCII(text) {
      return ascii
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
      .lowercased()
  }

  private static func normalizedASCII(_ text: String) -> String? {
    var text = text
    return text.withUTF8 { bytes -> String? in
      guard !bytes.contains(where: { $0 >= 0x80 }) else { return nil }
      // Foundation's whitespacesAndNewlines is U+0009...U+000D and U+0020 within ASCII.
      func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
      var start = 0
      var end = bytes.count
      while start < end, isSpace(bytes[start]) { start += 1 }
      while end > start, isSpace(bytes[end - 1]) { end -= 1 }
      return String(unsafeUninitializedCapacity: end - start) { buffer in
        for index in start..<end {
          let byte = bytes[index]
          buffer[index - start] = (0x41...0x5A).contains(byte) ? byte | 0x20 : byte
        }
        return end - start
      }
    }
  }

  public static func normalizedRecordIdentityPath(_ relativePath: String) -> String {
    // ASCII is already precomposed, and the ICU mapping costs microseconds per path.
    var text = relativePath
    if text.withUTF8({ !$0.contains { $0 >= 0x80 } }) {
      return relativePath
    }
    return relativePath.precomposedStringWithCanonicalMapping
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

  /// The query text and its words, parsed once so scoring 50k records does not re-split it per record.
  public struct PreparedQuery: Sendable {
    struct Term: Sendable {
      let text: String
      let utf8: [UInt8]
      let isASCII: Bool

      init(_ text: String) {
        self.text = text
        utf8 = Array(text.utf8)
        isASCII = !utf8.contains { $0 >= 0x80 }
      }
    }

    let phrase: Term
    let words: [Term]

    public init(_ query: FileSearchQuery) {
      phrase = Term(query.normalizedText)
      let words = query.normalizedText.split(whereSeparator: \.isWhitespace)
        .map(String.init).filter { $0.count >= 2 }
      // A lone word that is the whole query would only repeat the phrase score.
      self.words = words == [query.normalizedText] ? [] : words.map(Term.init)
    }
  }

  /// The better of the whole query and its words. Every word of two or more characters must match
  /// somewhere in the path, and the words score their average; a path with a space can spell the
  /// whole query loosely, which must not hide a stronger word match.
  public static func score(record: FileSearchRecord, query: FileSearchQuery) -> Int {
    score(record: record, prepared: PreparedQuery(query))
  }

  public static func score(record: FileSearchRecord, prepared: PreparedQuery) -> Int {
    var pathWords: [String]?
    let phrase = score(record: record, term: prepared.phrase, pathWords: &pathWords)
    guard !prepared.words.isEmpty else { return phrase }
    var total = 0
    for word in prepared.words {
      let wordScore = score(record: record, term: word, pathWords: &pathWords)
      guard wordScore > 0 else { return phrase }
      total += wordScore
    }
    return max(phrase, total / prepared.words.count)
  }

  private static func score(
    record: FileSearchRecord,
    term: PreparedQuery.Term,
    pathWords: inout [String]?
  ) -> Int {
    // Every signal needs the term's characters in order inside the normalized path, so a cheap byte
    // scan rejects most records before the ICU word tokenization.
    guard !term.text.isEmpty,
      isUTF8Subsequence(term.utf8, of: record.normalizedRelativePath)
    else {
      return 0
    }
    var score = 0
    if record.normalizedName == term.text {
      score += 1_000
    }
    if record.normalizedRelativePath.hasPrefix(term.text) {
      score += 600
    }
    let words = pathWords ?? normalizedQueryWords(record.relativePath)
    pathWords = words
    if words.contains(where: { $0.hasPrefix(term.text) }) {
      score += 300
    }
    // ASCII bytes never occur inside a multi-byte scalar, so the byte scan is already exact for them.
    if term.isASCII || isSubsequence(term.text, of: record.normalizedRelativePath) {
      score += 100
    }
    return score
  }

  private static func isUTF8Subsequence(_ needle: [UInt8], of haystack: String) -> Bool {
    var matched = 0
    for byte in haystack.utf8 where byte == needle[matched] {
      matched += 1
      if matched == needle.count { return true }
    }
    return false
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

  /// The same split as `normalizedWordTokens` for ASCII text, without per-`Character` property lookups.
  private static func asciiWordTokens(_ text: String) -> [String]? {
    var text = text
    return text.withUTF8 { bytes -> [String]? in
      guard !bytes.contains(where: { $0 >= 0x80 }) else { return nil }
      func isLower(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte) }
      func isUpper(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) }
      func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
      var tokens: [String] = []
      var start: Int?
      func finish(at end: Int) {
        guard let first = start else { return }
        tokens.append(
          String(unsafeUninitializedCapacity: end - first) { buffer in
            for index in first..<end {
              buffer[index - first] = isUpper(bytes[index]) ? bytes[index] | 0x20 : bytes[index]
            }
            return end - first
          })
        start = nil
      }
      for index in bytes.indices {
        let byte = bytes[index]
        guard isLower(byte) || isUpper(byte) || isDigit(byte) else {
          finish(at: index)
          continue
        }
        if start != nil, isUpper(byte), isLower(bytes[index - 1]) || isDigit(bytes[index - 1]) {
          finish(at: index)
        }
        if start == nil {
          start = index
        }
      }
      finish(at: bytes.count)
      return tokens
    }
  }

  private static func normalizedWordTokens(_ text: String) -> [String] {
    if let tokens = asciiWordTokens(text) {
      return tokens
    }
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
