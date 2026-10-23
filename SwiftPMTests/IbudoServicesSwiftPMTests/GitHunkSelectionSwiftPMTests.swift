import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

struct GitHunkSelectionSwiftPMTests {
  @Test func replacementAndLaterBlockUseDisplayedCoordinates() throws {
    let hunk = try parse("@@ -10,5 +10,6 @@\n before\n-old\n+new\n+extra\n separator\n-tail\n+tail changed\n after\n")
    for anchor in [1, 2, 3] {
      let selection = try #require(DiffHunkSelection(hunk: hunk, anchorLine: hunk.lines[anchor]))
      #expect(selection.indices == [1, 2, 3])
      #expect(selection.oldRange == DiffRange(start: 11, count: 1))
      #expect(selection.newRange == DiffRange(start: 11, count: 2))
      #expect(selection.additions == 2 && selection.deletions == 1)
    }
    let later = try #require(DiffHunkSelection(hunk: hunk, anchorLine: hunk.lines[6]))
    #expect(later.oldRange == DiffRange(start: 13, count: 1))
    #expect(later.newRange == DiffRange(start: 14, count: 1))
    let full = try #require(DiffHunkSelection(hunk: hunk, anchorLine: nil))
    #expect(full.oldRange == hunk.oldRange && full.newRange == hunk.newRange)
    #expect(full.additions == 3 && full.deletions == 2)
    #expect(DiffHunkSelection(hunk: hunk, anchorLine: hunk.lines[0]) == nil)
  }

  @Test func zeroLengthSidesUseGitPrecedingLineCoordinates() throws {
    for (patch, old, new) in [
      ("@@ -0,0 +1,2 @@\n+first\n+second\n", DiffRange(start: 0, count: 0), DiffRange(start: 1, count: 2)),
      ("@@ -1,2 +0,0 @@\n-first\n-second\n", DiffRange(start: 1, count: 2), DiffRange(start: 0, count: 0)),
      ("@@ -7,1 +7,2 @@\n before\n+added\n", DiffRange(start: 7, count: 0), DiffRange(start: 8, count: 1)),
      ("@@ -7,2 +7,1 @@\n before\n-deleted\n", DiffRange(start: 8, count: 1), DiffRange(start: 7, count: 0))
    ] {
      let hunk = try parse(patch)
      let anchor = try #require(hunk.lines.first { $0.kind == .addition || $0.kind == .deletion })
      let selection = try #require(DiffHunkSelection(hunk: hunk, anchorLine: anchor))
      #expect(selection.oldRange == old && selection.newRange == new)
    }
  }

  @Test func newlineMarkersDoNotSplitReplacementsOrIncreaseCounts() throws {
    let hunk = try parse("@@ -1,2 +1,2 @@\n \n-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file\n")
    let selection = try #require(DiffHunkSelection(hunk: hunk, anchorLine: hunk.lines[3]))
    #expect(selection.indices == [1, 3])
    #expect(selection.oldRange == DiffRange(start: 2, count: 1))
    #expect(selection.newRange == DiffRange(start: 2, count: 1))
    #expect(selection.additions == 1 && selection.deletions == 1)
  }

  private func parse(_ patch: String) throws -> DiffHunk {
    let document = GitUnifiedPatchParser().parse(Data(("diff --git a/file b/file\n--- a/file\n+++ b/file\n" + patch).utf8),
      lane: .unstaged, generation: 0, renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0))
    return try #require(document.files.first?.hunks?.first)
  }
}
