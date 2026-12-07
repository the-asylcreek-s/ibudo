import Foundation
import IbudoCore
import IbudoWebAssets
import XCTest
@testable import IbudoDiffRuntime

final class NativeSyntaxHighlighterSwiftPMTests: XCTestCase {
  func testRepresentativeLanguagesUseNativeJavaScriptCore() async throws {
    let examples = [
      ("Swift", "/* multiline\ncomment 👩🏽‍💻\n*/\nlet name = \"café\""),
      ("tsx", "const view = <div title=\"hello\">{42}</div>;"),
      ("svelte", "<script>const value = 42;</script><h1>{value}</h1>"),
      ("python", "# comment\ndef greet(name):\n    return 'hello ' + name"),
      ("json", "{\"count\": 42, \"enabled\": true}"),
      ("sh", "#!/bin/sh\necho \"hello $USER\""),
      ("nix", "{ pkgs }: { enabled = true; name = \"hello\"; }"),
    ]
    for (language, source) in examples {
      let tokens = try await highlightAfterWarmup(source, language: language, using: .shared)
      XCTAssertGreaterThan(Set(tokens.map(\.color)).count, 1, language)
      XCTAssertTrue(tokens.allSatisfy { $0.offset >= 0 && $0.offset + $0.length <= source.utf16.count })
    }
  }

  func testEveryBundledLanguageCompilesOnNativeOniguruma() async throws {
    struct Entry: Decodable { let canonical: String }
    let root = try XCTUnwrap(IbudoWebAssets.bundle.url(forResource: "NativeSyntax", withExtension: nil))
    let entries = try JSONDecoder().decode(
      [String: Entry].self, from: Data(contentsOf: root.appendingPathComponent("languages.json")))
    let highlighter = NativeSyntaxHighlighter()
    for language in Set(entries.values.map(\.canonical)).sorted() {
      do {
        _ = try await highlighter.highlight("hello 123 \"text\" // note", language: language)
      } catch NativeSyntaxHighlighter.Failure.tokenizationTimedOut {
        // The grammar loaded successfully. This test exercises grammar compilation.
      } catch {
        XCTFail("\(language): \(error)")
      }
    }
  }

  func testColdGrammarHighlightingMatchesWarmResultOrRetriesAfterTimeout() async throws {
    let highlighter = NativeSyntaxHighlighter()
    let source = "const view = <div title=\"hello\">{42}</div>;"
    let cold = try await highlightAllowingTimeout(source, language: "tsx", using: highlighter)
    let warm = try await highlightAfterWarmup(source, language: "tsx", using: highlighter)
    if let cold { XCTAssertEqual(cold, warm) }
    XCTAssertGreaterThan(Set(warm.map(\.color)).count, 3)
  }

  func testMultilineStateAndUnicodeOffsets() async throws {
    let source = "/* first\ncomment 👩🏽‍💻\n*/\nlet name = \"café\""
    let tokens = try await highlightAfterWarmup(source, language: "swift", using: .shared)
    let text = source as NSString
    let comment = tokens.first { text.substring(with: NSRange(location: $0.offset, length: $0.length)).contains("comment") }
    XCTAssertEqual(comment?.color, tokens.first?.color)
    XCTAssertNotNil(comment)
    let repeated = try await NativeSyntaxHighlighter.shared.highlight(source, language: "swift")
    XCTAssertEqual(tokens, repeated)
  }

  func testUnsupportedAndOversizedSourcesRemainPlain() async throws {
    let unknown = try await NativeSyntaxHighlighter.shared.highlight("hello", language: "not-a-language")
    XCTAssertTrue(unknown.isEmpty)
    let long = try await NativeSyntaxHighlighter.shared.highlight(String(repeating: "a", count: 10001), language: "swift")
    XCTAssertTrue(long.isEmpty)
    let large = try await NativeSyntaxHighlighter.shared.highlight(String(repeating: "let x = 1\n", count: 30000), language: "swift")
    XCTAssertTrue(large.isEmpty)
  }

  func testCancelledRequestThrows() async {
    let task = Task {
      try Task.checkCancellation()
      return try await NativeSyntaxHighlighter.shared.highlight("let name = 1", language: "swift")
    }
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Cancelled requests must not publish syntax tokens")
    } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
  }

  private func highlightAllowingTimeout(
    _ source: String, language: String, using highlighter: NativeSyntaxHighlighter
  ) async throws -> [NativeSyntaxToken]? {
    do {
      return try await highlighter.highlight(source, language: language)
    } catch NativeSyntaxHighlighter.Failure.tokenizationTimedOut {
      return nil
    }
  }

  private func highlightAfterWarmup(
    _ source: String, language: String, using highlighter: NativeSyntaxHighlighter
  ) async throws -> [NativeSyntaxToken] {
    let deadline = ContinuousClock.now + .seconds(30)
    repeat {
      if let tokens = try await highlightAllowingTimeout(source, language: language, using: highlighter) {
        return tokens
      }
    } while ContinuousClock.now < deadline
    throw NativeSyntaxHighlighter.Failure.tokenizationTimedOut
  }
}
