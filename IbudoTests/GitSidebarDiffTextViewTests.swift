import AppKit
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitSidebarDiffTextViewTests: XCTestCase {
  func testFinalEmptyChangedLineHasAGlyphFragment() throws {
    for kind in [DiffLineKind.addition, .deletion] {
      let view = GitSidebarDiffTextView()
      view.update(hunks: [hunk(["Unicode 👩🏽‍💻 é", ""], kind: kind)])
      _ = view.size(for: 500)
      let layout = try XCTUnwrap(view.layoutManager)
      let finalCharacter = (view.string as NSString).length - 1
      var finalRowWasEnumerated = false
      layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
        _, _, _, glyphs, _ in
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        if NSLocationInRange(finalCharacter, characters) { finalRowWasEnumerated = true }
      }
      XCTAssertEqual(view.string.suffix(2), "\n\n")
      XCTAssertTrue(finalRowWasEnumerated, "The last empty row must participate in gutter/background drawing")
    }
  }

  func testWrappingRecomputesHeightWhenWidthOrContentChanges() {
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk([String(repeating: "wrapped code 👩🏽‍💻 ", count: 40)])])
    let narrow = view.size(for: 180)
    let wide = view.size(for: 700)
    XCTAssertGreaterThan(narrow.height, wide.height)
    XCTAssertEqual(view.size(for: 180), narrow)

    view.update(hunks: [hunk(["short"])])
    XCTAssertLessThan(view.size(for: 180).height, narrow.height)
  }

  func testIdenticalUpdatePreservesUnicodeSelectionWithoutGutterText() {
    let view = GitSidebarDiffTextView()
    let content = "let emoji = \"👩🏽‍💻\""
    let hunks = [hunk([content])]
    view.update(hunks: hunks)
    _ = view.size(for: 300)
    let selection = (view.string as NSString).range(of: content)
    view.setSelectedRange(selection)

    view.update(hunks: hunks)
    XCTAssertEqual(view.selectedRange(), selection)
    XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), content)
    XCTAssertFalse(view.isEditable)
    XCTAssertTrue(view.isSelectable)

    view.update(hunks: [hunk([""])])
    XCTAssertLessThanOrEqual(NSMaxRange(view.selectedRange()), (view.string as NSString).length)
  }

  func testInstallingTextDefersLayoutUntilTheWrappingWidthIsKnown() throws {
    let view = GitSidebarDiffTextView()
    view.update(hunks: [hunk((1...1_000).map { "row \($0) Unicode 👩🏽‍💻" })])
    let layout = try XCTUnwrap(view.layoutManager)
    XCTAssertEqual(layout.firstUnlaidCharacterIndex(), 0,
      "Installing text must not lay out the document in the initial zero-width container")
    _ = view.size(for: 400)
    XCTAssertEqual(layout.firstUnlaidCharacterIndex(), (view.string as NSString).length)
  }

  func testTenThousandLinePreviewIncludesLastLineAndReleasesOldContent() {
    let view = GitSidebarDiffTextView()
    let lines = (1...10_000).map { "row \($0) Unicode 👩🏽‍💻" }
    view.update(hunks: [hunk(lines)])
    _ = view.size(for: 400)
    XCTAssertTrue(view.string.hasSuffix("row 10000 Unicode 👩🏽‍💻\n"))
    let lastLine = (view.string as NSString).range(of: "row 10000 Unicode 👩🏽‍💻")
    view.setSelectedRange(lastLine)
    XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "row 10000 Unicode 👩🏽‍💻")
    view.update(hunks: [hunk(["short"])])
    XCTAssertFalse(view.string.contains("row 10000"))
    XCTAssertLessThan(view.size(for: 400).height, 100)
  }

  private func hunk(_ lines: [String], kind: DiffLineKind = .addition) -> DiffHunk {
    DiffHunk(hunkID: "file:hunk", header: "@@ -1,1 +1,\(lines.count) @@",
      oldRange: DiffRange(start: 1, count: 1), newRange: DiffRange(start: 1, count: lines.count),
      lines: lines.enumerated().map { offset, content in
        DiffLine(lineID: "file:\(offset)", kind: kind,
          oldLineNumber: kind == .addition ? nil : offset + 1,
          newLineNumber: kind == .deletion ? nil : offset + 1, content: content)
      })
  }
}
