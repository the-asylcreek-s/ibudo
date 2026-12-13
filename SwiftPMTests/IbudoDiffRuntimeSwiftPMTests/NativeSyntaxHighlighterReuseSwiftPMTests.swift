import IbudoCore
import XCTest

@testable import IbudoDiffRuntime

final class NativeSyntaxHighlighterReuseSwiftPMTests: XCTestCase {
  private func keywordStringTheme(keyword: String, string: String) -> ThemeDefinition {
    var theme = ThemeDefinition.gruvboxDark
    theme.syntax = [
      .init(scopes: ["source"], foreground: ThemeColor(hex: "#111111")),
      .init(scopes: ["keyword"], foreground: ThemeColor(hex: keyword)),
      .init(scopes: ["string"], foreground: ThemeColor(hex: string)),
    ]
    return theme
  }

  func testThemeSwapKeepsTheEngineAndMatchesAFreshHighlighter() async throws {
    let source = "/* c */\nlet value = \"text\"\nfunc f() { return }"
    let first = keywordStringTheme(keyword: "#ff0000", string: "#00ff00")
    let second = keywordStringTheme(keyword: "#0000ff", string: "#ffff00")
    func fresh(_ theme: ThemeDefinition) async throws -> [NativeSyntaxToken] {
      let highlighter = NativeSyntaxHighlighter()
      highlighter.setTheme(theme)
      return try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: highlighter)
    }
    let expectedFirst = try await fresh(first)
    let expectedSecond = try await fresh(second)
    XCTAssertNotEqual(expectedFirst.map(\.color), expectedSecond.map(\.color))

    let live = NativeSyntaxHighlighter()
    _ = try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: live)
    XCTAssertEqual(live.engineBuildCount, 1)
    for (theme, expected) in [(first, expectedFirst), (second, expectedSecond), (first, expectedFirst)] {
      live.setTheme(theme)
      let tokens = try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: live)
      XCTAssertEqual(tokens, expected)
    }
    XCTAssertEqual(live.engineBuildCount, 1, "A theme switch must not rebuild the JavaScriptCore context")
  }

  func testConsecutiveThemeSwapsBeforeHighlightApplyTheLatestTheme() async throws {
    let source = "let value = \"text\""
    let first = keywordStringTheme(keyword: "#ff0000", string: "#00ff00")
    let second = keywordStringTheme(keyword: "#0000ff", string: "#ffff00")
    let expectedFirst = try await {
      let highlighter = NativeSyntaxHighlighter()
      highlighter.setTheme(first)
      return try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: highlighter)
    }()
    let expectedSecond = try await {
      let highlighter = NativeSyntaxHighlighter()
      highlighter.setTheme(second)
      return try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: highlighter)
    }()

    let live = NativeSyntaxHighlighter()
    _ = try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: live)
    // Two back-to-back theme swaps without an intervening highlight must still apply the second theme.
    live.setTheme(first)
    live.setTheme(second)
    let afterTwoSwaps = try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: live)
    XCTAssertEqual(afterTwoSwaps, expectedSecond)

    live.setTheme(second)
    live.setTheme(first)
    let afterTwoMoreSwaps = try await NativeSyntaxTestSupport.highlight(source, language: "swift", using: live)
    XCTAssertEqual(afterTwoMoreSwaps, expectedFirst)
    XCTAssertEqual(live.engineBuildCount, 1)
  }

  private let numberedSource = (1...40).map { line -> String in
    switch line {
    case 3: return "/* comment begins"
    case 4: return "still the comment"
    case 5: return "ends */ let a = 1"
    default: return "let v\(line) = \"s\(line)\" // c\(line)"
    }
  }.joined(separator: "\n")

  func testMaxLineTokensEqualTheFullHighlightForThoseLines() async throws {
    let highlighter = NativeSyntaxHighlighter()
    let full = try await NativeSyntaxTestSupport.highlight(numberedSource, language: "swift", using: highlighter)
    for limit in [1, 4, 5, 12, 39] {
      let lines = numberedSource.split(separator: "\n", omittingEmptySubsequences: false).prefix(limit)
      let end = lines.joined(separator: "\n").utf16.count
      let isolated = NativeSyntaxHighlighter()
      let limited = try await NativeSyntaxTestSupport.highlight(
        numberedSource, language: "swift", maxLine: limit, using: isolated)
      XCTAssertEqual(limited, full.filter { $0.offset + $0.length <= end }, "maxLine \(limit)")
    }
    let beyond = try await NativeSyntaxTestSupport.highlight(
      numberedSource, language: "swift", maxLine: 500, using: NativeSyntaxHighlighter())
    XCTAssertEqual(beyond, full)
    let none = try await highlighter.highlight(numberedSource, language: "swift", maxLine: 0)
    XCTAssertTrue(none.isEmpty)
  }

  func testMaxLineHonorsTheTaskLocalLimit() async throws {
    let explicit = try await NativeSyntaxTestSupport.highlight(
      numberedSource, language: "swift", maxLine: 6, using: NativeSyntaxHighlighter())
    let local = try await NativeSyntaxLineLimit.$current.withValue(6) {
      try await NativeSyntaxTestSupport.highlight(numberedSource, language: "swift", using: NativeSyntaxHighlighter())
    }
    XCTAssertEqual(local, explicit)
  }

  func testCachedResultsSatisfyOnlyRequestsTheyCover() async throws {
    let highlighter = NativeSyntaxHighlighter()
    func request(_ maxLine: Int?) async throws -> Bool {
      var hit = false
      _ = try await NativeSyntaxTestSupport.highlight(
        numberedSource, language: "swift", maxLine: maxLine, using: highlighter) { hit = $0 }
      return hit
    }
    let steps: [(maxLine: Int?, cached: Bool, why: String)] = [
      (5, false, "first request"),
      (5, true, "same coverage"),
      (3, true, "a truncated result covers smaller limits"),
      (10, false, "a truncated result must not answer a larger limit"),
      (nil, false, "a truncated result must not answer a full request"),
      (nil, true, "a full result answers a full request"),
      (30, true, "a full result answers any limit"),
    ]
    for step in steps {
      let cached = try await request(step.maxLine)
      XCTAssertEqual(cached, step.cached, step.why)
    }
  }

  func testThemeChangeDropsCachedResults() async throws {
    let highlighter = NativeSyntaxHighlighter()
    var hit = false
    _ = try await NativeSyntaxTestSupport.highlight("let a = 1", language: "swift", using: highlighter)
    highlighter.setTheme(keywordStringTheme(keyword: "#ff0000", string: "#00ff00"))
    _ = try await NativeSyntaxTestSupport.highlight(
      "let a = 1", language: "swift", using: highlighter) { hit = $0 }
    XCTAssertFalse(hit)
  }
}
