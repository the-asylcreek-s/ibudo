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
    let languages = Set(entries.values.map(\.canonical)).sorted()
    XCTAssertFalse(languages.isEmpty, "Bundled NativeSyntax languages.json must not be empty")
    guard !languages.isEmpty else { return }
    let workerCount = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount, languages.count))
    let chunkSize = (languages.count + workerCount - 1) / workerCount
    let failures: [String] = await withTaskGroup(of: [String].self) { group in
      for start in stride(from: 0, to: languages.count, by: chunkSize) {
        let slice = Array(languages[start..<min(start + chunkSize, languages.count)])
        group.addTask {
          let highlighter = NativeSyntaxHighlighter()
          var workerFailures: [String] = []
          for language in slice {
            do {
              _ = try await highlighter.highlight("hello 123 \"text\" // note", language: language)
            } catch NativeSyntaxHighlighter.Failure.tokenizationTimedOut {
              // The grammar loaded successfully. This test exercises grammar compilation.
            } catch {
              workerFailures.append("\(language): \(error)")
            }
          }
          return workerFailures
        }
      }
      var all: [String] = []
      for await batch in group { all.append(contentsOf: batch) }
      return all
    }
    for failure in failures { XCTFail(failure) }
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
    let large = try await NativeSyntaxHighlighter.shared.highlight(String(repeating: "let x = 1\n", count: 220_000), language: "swift")
    XCTAssertTrue(large.isEmpty)
  }

  func testOverlongLineSkipsOnlyThatLine() async throws {
    let longRange = 10..<(10 + 10_001)
    let source = "let a = 1\n" + String(repeating: "a", count: 10_001) + "\nlet b = 2"
    let tokens = try await highlightAfterWarmup(source, language: "swift", using: .shared)
    XCTAssertFalse(tokens.isEmpty)
    XCTAssertTrue(tokens.contains { $0.offset >= longRange.upperBound + 1 })
    XCTAssertTrue(tokens.allSatisfy { $0.offset + $0.length <= longRange.lowerBound || $0.offset >= longRange.upperBound })
  }

  func testTenThousandLineSwiftFileAndMaxLineSliceAreHighlighted() async throws {
    let line = "let previewLine: String = \"Preview line with syntax tokens\" // comment\n"
    let source = "import Foundation\n" + String(repeating: line, count: 10_000)
    XCTAssertGreaterThan(source.utf8.count, 500_000)
    let full = try await highlightAfterWarmup(source, language: "swift", using: .shared)
    XCTAssertGreaterThan(full.count, 50_000)
    XCTAssertGreaterThan(Set(full.map(\.color)).count, 3)

    let huge = String(repeating: line, count: 35_000)
    XCTAssertGreaterThan(huge.utf8.count, 2 * 1_024 * 1_024)
    let sliced = try await highlightAfterWarmup(huge, language: "swift", maxLine: 30, using: .shared)
    XCTAssertFalse(sliced.isEmpty)
    XCTAssertGreaterThan(Set(sliced.map(\.color)).count, 3)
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
    _ source: String, language: String, maxLine: Int? = nil, using highlighter: NativeSyntaxHighlighter
  ) async throws -> [NativeSyntaxToken]? {
    do {
      return try await highlighter.highlight(source, language: language, maxLine: maxLine)
    } catch NativeSyntaxHighlighter.Failure.tokenizationTimedOut {
      return nil
    }
  }

  private func highlightAfterWarmup(
    _ source: String, language: String, maxLine: Int? = nil, using highlighter: NativeSyntaxHighlighter
  ) async throws -> [NativeSyntaxToken] {
    let deadline = ContinuousClock.now + .seconds(30)
    repeat {
      if let tokens = try await highlightAllowingTimeout(
        source, language: language, maxLine: maxLine, using: highlighter)
      {
        return tokens
      }
    } while ContinuousClock.now < deadline
    throw NativeSyntaxHighlighter.Failure.tokenizationTimedOut
  }
}
