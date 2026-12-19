import IbudoCore
import XCTest

@testable import IbudoDiffRuntime

final class NativeSyntaxRecentResultsSwiftPMTests: XCTestCase {
  private func key(_ source: String) -> NativeSyntaxRecentResults.Key {
    .init(language: "swift", themeID: 0, source: source)
  }

  private func tokens(_ count: Int) -> [NativeSyntaxToken] {
    (0..<count).map { NativeSyntaxToken(offset: $0, length: 1, color: "#ffffff") }
  }

  /// Budget that holds exactly `entries` results of `tokenCount` tokens.
  private func results(entries: Int, tokenCount: Int) -> NativeSyntaxRecentResults {
    NativeSyntaxRecentResults(byteBudget: entries * NativeSyntaxRecentResults.cost(of: tokens(tokenCount)))
  }

  func testEvictsOldestFirstToStayWithinBudget() {
    var recent = results(entries: 2, tokenCount: 10)
    for name in ["a", "b", "c"] { recent.insert(tokens(10), for: key(name), coveredLines: nil) }
    XCTAssertNil(recent.tokens(for: key("a"), maxLine: nil))
    XCTAssertNotNil(recent.tokens(for: key("b"), maxLine: nil))
    XCTAssertNotNil(recent.tokens(for: key("c"), maxLine: nil))
    XCTAssertLessThanOrEqual(recent.totalBytes, recent.byteBudget)
  }

  func testOversizeEntryIsNotCachedAndEvictsNothing() {
    var recent = results(entries: 2, tokenCount: 10)
    recent.insert(tokens(10), for: key("a"), coveredLines: nil)
    let before = recent.totalBytes
    recent.insert(tokens(1_000), for: key("big"), coveredLines: nil)
    XCTAssertNil(recent.tokens(for: key("big"), maxLine: nil))
    XCTAssertNotNil(recent.tokens(for: key("a"), maxLine: nil))
    XCTAssertEqual(recent.totalBytes, before)
  }

  func testReinsertReplacesCost() {
    var recent = results(entries: 4, tokenCount: 10)
    recent.insert(tokens(10), for: key("a"), coveredLines: nil)
    recent.insert(tokens(2), for: key("a"), coveredLines: nil)
    XCTAssertEqual(recent.totalBytes, NativeSyntaxRecentResults.cost(of: tokens(2)))
  }

  func testHitRefreshesRecency() {
    var recent = results(entries: 2, tokenCount: 10)
    recent.insert(tokens(10), for: key("a"), coveredLines: nil)
    recent.insert(tokens(10), for: key("b"), coveredLines: nil)
    _ = recent.tokens(for: key("a"), maxLine: nil)
    recent.insert(tokens(10), for: key("c"), coveredLines: nil)
    XCTAssertNotNil(recent.tokens(for: key("a"), maxLine: nil))
    XCTAssertNil(recent.tokens(for: key("b"), maxLine: nil))
  }

  func testRemoveAllResetsTotal() {
    var recent = results(entries: 2, tokenCount: 10)
    recent.insert(tokens(10), for: key("a"), coveredLines: nil)
    recent.removeAll()
    XCTAssertEqual(recent.totalBytes, 0)
    XCTAssertNil(recent.tokens(for: key("a"), maxLine: nil))
  }
}
