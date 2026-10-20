import Foundation
import IbudoCore
import Testing

struct DiffSyntaxSourceSwiftPMTests {
  @Test func reconstructsSeparateRevisionsAndMapsAcrossHiddenContext() throws {
    let full = fixture()
    let visible = fixture(sparse: true)
    let source = try DiffSyntaxSource(visible: visible, expanded: full)
    #expect(source.oldText == "/*\nhidden comment\n*/\nlet old = 1")
    #expect(source.newText == "/*\nhidden comment\n*/\nlet new = 2")
    let oldOffset = (source.oldText as NSString).range(of: "old").location
    let newOffset = (source.newText as NSString).range(of: "new").location
    let colors = source.highlights(old: [token(oldOffset, 3, "#ff0000")], new: [token(newOffset, 3, "#00ff00")])
    let sparseColors = colors.tokens(for: visible.hunks!)
    #expect(sparseColors["old"] == [token(4, 3, "#ff0000")])
    #expect(sparseColors["new"] == [token(4, 3, "#00ff00")])
    #expect(colors.tokens(for: full.hunks!)["context-2"] == [])
  }

  @Test func multilineTokensClipToSourceLinesAndKeepUTF16Offsets() throws {
    let text = "👩🏽‍💻 café"
    let lines = [context(1, text), context(2, ""), context(3, "last\r")]
    let file = file(lines, old: DiffRange(start: 1, count: 3), new: DiffRange(start: 1, count: 3))
    let source = try DiffSyntaxSource(visible: file, expanded: file)
    #expect(source.newText == text + "\n\nlast\r")
    let colors = source.highlights(old: [], new: [token(0, source.newText.utf16.count, "#abcdef")])
      .tokens(for: file.hunks!)
    #expect(colors["context-1"] == [token(0, text.utf16.count, "#abcdef")])
    #expect(colors["context-2"] == [])
    #expect(colors["context-3"] == [token(0, 5, "#abcdef")])
  }

  @Test func refusesMissingPrefixesGapsAndChangedSource() throws {
    let sparse = fixture(sparse: true)
    #expect(throws: DiffContextExpansion.Failure.self) { try DiffSyntaxSource(visible: sparse, expanded: sparse) }
    #expect(throws: DiffContextExpansion.Failure.self) {
      try DiffSyntaxSource(visible: sparse, expanded: fixture(replacement: "other edit"))
    }
    let gap = file([context(1, "first"), context(3, "third")],
      old: DiffRange(start: 1, count: 2), new: DiffRange(start: 1, count: 2))
    #expect(throws: DiffContextExpansion.Failure.self) { try DiffSyntaxSource(visible: gap, expanded: gap) }
  }

  @Test func emptySidesAndRealBlankLinesAreRetained() throws {
    for deletion in [false, true] {
      let lines = ["text", ""].enumerated().map { index, text in
        DiffLine(lineID: "l\(index)", kind: deletion ? .deletion : .addition,
          oldLineNumber: deletion ? index + 1 : nil, newLineNumber: deletion ? nil : index + 1, content: text)
      }
      let populated = DiffRange(start: 1, count: 2)
      let empty = DiffRange(start: 0, count: 0)
      let file = file(lines, old: deletion ? populated : empty, new: deletion ? empty : populated)
      let source = try DiffSyntaxSource(visible: file, expanded: file)
      #expect(source.oldText == (deletion ? "text\n" : ""))
      #expect(source.newText == (deletion ? "" : "text\n"))
    }
  }

  @Test func revealedLineMustStillMatchSourceAndContextUsesNewRevision() throws {
    let full = fixture()
    let source = try DiffSyntaxSource(visible: fixture(sparse: true), expanded: full)
    let colors = source.highlights(old: [token(0, 2, "#ff0000")], new: [token(0, 2, "#00ff00")])
    #expect(colors.tokens(for: full.hunks!)["context-1"] == [token(0, 2, "#00ff00")])
    let changed = file([context(1, "//")], old: DiffRange(start: 1, count: 1), new: DiffRange(start: 1, count: 1))
    #expect(colors.tokens(for: changed.hunks!)["context-1"] == nil)
  }

  private func token(_ offset: Int, _ length: Int, _ color: String) -> NativeSyntaxToken {
    NativeSyntaxToken(offset: offset, length: length, color: color)
  }

  private func context(_ number: Int, _ text: String) -> DiffLine {
    DiffLine(lineID: "context-\(number)", kind: .context, oldLineNumber: number, newLineNumber: number, content: text)
  }

  private func fixture(sparse: Bool = false, replacement: String = "let new = 2") -> DiffFile {
    let lines = (sparse ? [] : [context(1, "/*"), context(2, "hidden comment"), context(3, "*/")]) + [
      DiffLine(lineID: "old", kind: .deletion, oldLineNumber: 4, newLineNumber: nil, content: "let old = 1"),
      DiffLine(lineID: "new", kind: .addition, oldLineNumber: nil, newLineNumber: 4, content: replacement)
    ]
    let range = DiffRange(start: sparse ? 4 : 1, count: sparse ? 1 : 4)
    return file(lines, old: range, new: range)
  }

  private func file(_ lines: [DiffLine], old: DiffRange, new: DiffRange) -> DiffFile {
    DiffFile(fileID: "f", displayPath: "file.swift", oldDisplayPath: nil, status: .modified,
      stats: DiffStats(additions: 1, deletions: 1), language: "swift", isBinary: false, isGenerated: false,
      sizeClass: .renderable, sizeReasons: [], hunks: [DiffHunk(hunkID: "h", header: "", oldRange: old, newRange: new, lines: lines)],
      fallback: nil, lane: .unstaged)
  }
}
