import Foundation
import IbudoCore
import Testing

/// The ASCII, prefilter and top-K fast paths must rank exactly like the ICU-based code they replace.
@Suite("FileSearchScoringFastPathSwiftPMTests")
struct FileSearchScoringFastPathSwiftPMTests {
  @Test
  func asciiNormalizationMatchesICUFolding() {
    var samples = (0..<128).map { String(UnicodeScalar(UInt8($0))) }
    samples += ["Hello World", "  PADDED\t", "\n\rMixed Case.SWIFT\u{0B}\u{0C} ", "a\u{1C}b", "", "   "]
    samples += (0..<128).map { "x" + String(UnicodeScalar(UInt8($0))) + "Y" }

    for sample in samples {
      #expect(
        FileSearchPolicy.normalizedPathText(sample) == Self.icuNormalized(sample),
        "\(sample.debugDescription)")
    }
  }

  @Test
  func wordTokensMatchTheCharacterWalk() {
    let samples = [
      "Sources/AppViewController.swift", "HTTPServer2Go.swift", "a_b-c d.e", "ABC", "abcDEF1Gh",
      "README.md", "  spaced  out  ", "", "123", "Résumé Final.md", "ÜberFoo/Straße.txt",
      "日本語/ファイル.txt", "mixÜber", "a\r\nb",
    ]
    for sample in samples {
      #expect(
        FileSearchPolicy.normalizedQueryWords(sample) == Self.referenceWords(sample),
        "\(sample.debugDescription)")
    }
  }

  @Test
  func preparedScoreMatchesTheOriginalPerWordScoring() throws {
    let paths = [
      "Sources/AppViewController.swift", "docs/Résumé Final.md", "src/ÜberFoo/Straße.txt",
      "A B/c d.txt", "x/HTTPServer2Go.swift", "README.md", "a/b/c/deep file name.rs",
      "日本語/ファイル.txt", "Tests/AppViewControllerTests.swift", "view/view.swift",
    ]
    let records = try paths.map {
      try FileSearchRecord(rootPath: "/p", absolutePath: "/p/" + $0, kind: .file)
    }
    let queries = [
      "app", "view ctrl", "résumé", "uber", "strasse", "http server", "readme", "d.t", "日本",
      "ファ", "", " ", "a b", "zzz", "swift", "2go", "view view", "App View", "s", "sources/app",
      "ÜBER", "view  swift",
    ]
    for text in queries {
      let query = FileSearchQuery(rawText: text)
      let prepared = FileSearchPolicy.PreparedQuery(query)
      for record in records {
        let expected = Self.referenceScore(record: record, query: query)
        #expect(FileSearchPolicy.score(record: record, query: query) == expected)
        #expect(FileSearchPolicy.score(record: record, prepared: prepared) == expected)
      }
    }
  }

  @Test
  func boundedSelectionKeepsTheBestInRankOrderAndTiesInArrivalOrder() {
    let values = (0..<500).map { ($0 * 37) % 41 }
    var selection = FileSearchBoundedSelection<(value: Int, arrival: Int)>(limit: 25) {
      $0.value > $1.value
    }
    for (arrival, value) in values.enumerated() {
      selection.insert((value, arrival))
    }

    let expected = values.enumerated().map { (value: $0.element, arrival: $0.offset) }
      .sorted { ($0.value, $1.arrival) > ($1.value, $0.arrival) }.prefix(25)
    #expect(selection.elements.map(\.arrival) == expected.map(\.arrival))
  }

  private static func icuNormalized(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
      .lowercased()
  }

  /// The tokenizer as it was before the ASCII fast path.
  private static func referenceWords(_ text: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    func append() {
      let normalized = icuNormalized(current)
      if !normalized.isEmpty { tokens.append(normalized) }
      current.removeAll()
    }
    for character in text {
      guard character.isLetter || character.isNumber else {
        append()
        continue
      }
      if character.isUppercase, let previous = current.last,
        previous.isLowercase || previous.isNumber
      {
        append()
      }
      current.append(character)
    }
    append()
    return tokens
  }

  /// `score` as it was before parsing the query once and filtering by subsequence first.
  private static func referenceScore(record: FileSearchRecord, query: FileSearchQuery) -> Int {
    func part(_ text: String) -> Int {
      let signals = FileSearchPolicy.rankSignals(record: record, query: FileSearchQuery(rawText: text))
      return (signals.exactBasenameMatch ? 1_000 : 0) + (signals.relativePathPrefixMatch ? 600 : 0)
        + (signals.wordPrefixMatch ? 300 : 0) + (signals.fuzzyPathMatch ? 100 : 0)
    }
    let phrase = part(query.normalizedText)
    let words = query.normalizedText.split(whereSeparator: \.isWhitespace)
      .map(String.init).filter { $0.count >= 2 }
    let scores = words.map(part)
    guard !scores.isEmpty, !scores.contains(0) else { return phrase }
    return max(phrase, scores.reduce(0, +) / scores.count)
  }
}
