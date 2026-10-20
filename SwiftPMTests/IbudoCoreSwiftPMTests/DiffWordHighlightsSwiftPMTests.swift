import Foundation
import IbudoCore
import XCTest

final class DiffWordHighlightsSwiftPMTests: XCTestCase {
  func testSeparateWordEditsLeaveSharedTextUnmarked() {
    let lines = [line(.deletion, "let name = load(oldValue, false)"), line(.addition, "let name = load(newValue, true)")]
    XCTAssertEqual(marked(lines), [["oldValue", "false"], ["newValue", "true"]])
  }

  func testInsertionsPunctuationAndWhitespace() {
    XCTAssertEqual(marked([line(.deletion, "call(value)"), line(.addition, "call(value, extra)")]), [[], [", extra"]])
    XCTAssertEqual(marked([line(.deletion, "a == b"), line(.addition, "a != b")]), [["="], ["!"]])
    XCTAssertEqual(marked([line(.deletion, "  value"), line(.addition, "\tvalue")]), [["  "], ["\t"]])
  }

  func testUnicodeRangesKeepGraphemesWholeAndUseUTF16Offsets() {
    XCTAssertEqual(marked([line(.deletion, "👩🏽‍💻 café = old"), line(.addition, "👩🏽‍💻 café = new")]), [["old"], ["new"]])
    XCTAssertEqual(marked([line(.deletion, "let value = 👩🏽‍💻"), line(.addition, "let value = 🧑🏾‍🚀")]), [["👩🏽‍💻"], ["🧑🏾‍🚀"]])
    XCTAssertEqual(marked([line(.deletion, "é"), line(.addition, "ó")]), [["é"], ["ó"]])
  }

  func testOnlyBalancedAdjacentReplacementGroupsAreCompared() {
    let lines = [line(.deletion, "old one"), line(.deletion, "old two"), line(.addition, "new one")]
    XCTAssertEqual(marked(lines), [[], [], []])
    XCTAssertEqual(marked([line(.deletion, "old"), line(.context, "context"), line(.addition, "new")]), [[], [], []])
    XCTAssertEqual(marked([line(.deletion, "a = old"), line(.deletion, "b = before"),
      line(.addition, "a = new"), line(.addition, "b = after")]), [["old"], ["before"], ["new"], ["after"]])
  }

  func testEmptyLinesAndNoNewlineSentinels() {
    XCTAssertEqual(marked([line(.deletion, ""), line(.addition, "new")]), [[], ["new"]])
    XCTAssertEqual(marked([line(.deletion, "old"), line(.noNewline, "No newline"),
      line(.addition, "new"), line(.noNewline, "No newline")]), [["old"], [], ["new"], []])
  }

  func testLargeInputsFallBackToLineShading() {
    let long = String(repeating: "word ", count: 1_000)
    XCTAssertEqual(marked([line(.deletion, long), line(.addition, long + "new")]), [[], []])
    let tokens = String(repeating: "a+", count: 300)
    XCTAssertEqual(marked([line(.deletion, tokens), line(.addition, tokens + "new")]), [[], []])
    let old = String(repeating: "a+", count: 200), new = String(repeating: "b-", count: 200)
    let lines = (0..<20).map { _ in line(.deletion, old) } + (0..<20).map { _ in line(.addition, new) }
    let highlights = marked(lines)
    XCTAssertFalse(highlights[0].isEmpty)
    XCTAssertTrue(highlights[19].isEmpty, "Exhausted comparison work must fall back to line shading")
  }

  private func line(_ kind: DiffLineKind, _ content: String) -> DiffLine {
    DiffLine(lineID: UUID().uuidString, kind: kind, oldLineNumber: nil, newLineNumber: nil, content: content)
  }

  private func marked(_ lines: [DiffLine]) -> [[String]] {
    let hunk = DiffHunk(hunkID: "h", header: "", oldRange: DiffRange(start: 1, count: 1),
      newRange: DiffRange(start: 1, count: 1), lines: lines)
    let ranges = DiffWordHighlights.ranges(in: hunk)
    return lines.map { line in (ranges[line.lineID] ?? []).map { (line.content as NSString).substring(with: $0) } }
  }
}
