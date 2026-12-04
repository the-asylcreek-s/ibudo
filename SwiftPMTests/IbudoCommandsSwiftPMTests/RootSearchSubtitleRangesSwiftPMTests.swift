import IbudoCommands
import IbudoCore
import Testing

struct RootSearchSubtitleRangesSwiftPMTests {
  // "ibudocommands/rootsearch/palettescope.swift": the directory words start at 0, 14 and 25.
  private static let path = "IbudoCommands/RootSearch/PaletteScope.swift"
  private static let files = PaletteScopes.scope(id: "files")

  private func ranges(_ query: String, row: RootSearchRow = RootSearchRowFixture.file(path))
    -> [RootSearchMatchRange]
  {
    RootSearchEngine().search(
      RootSearchQuery(query), rows: [row], usage: [:], context: .empty, limit: 5,
      scope: row.kind == .file ? Self.files : nil
    ).sections.flatMap(\.rows).first?.subtitleRanges ?? []
  }

  private func range(_ location: Int, _ length: Int) -> RootSearchMatchRange {
    RootSearchMatchRange(location: location, length: length)
  }

  @Test
  func aContiguousWordHighlightsItsFirstOccurrenceInThePath() {
    #expect(ranges("scope") == [range(32, 5)])
    #expect(ranges("rootsearch") == [range(14, 10)])
  }

  @Test
  func wordsUnionAndAdjacentRangesMerge() {
    #expect(ranges("palette scope") == [range(25, 12)])
    #expect(ranges("commands scope") == [range(5, 8), range(32, 5)])
  }

  @Test
  func aPathSubsequenceHighlightsItsCharactersInOrder() {
    #expect(ranges("rootsearchpal") == [range(14, 10), range(25, 3)])
  }

  @Test
  func commandSubtitlesHighlightSubstringsOnly() {
    let row = RootSearchRowFixture.action(
      actionID: "x.copy", title: "Copy", subtitle: "Diagnostics")
    #expect(ranges("gnos", row: row) == [range(3, 4)])
  }

  @Test
  func aTitleOnlyMatchLeavesTheSubtitleAlone() {
    let row = RootSearchRowFixture.action(
      actionID: "x.copy", title: "Copy", subtitle: "Diagnostics")
    #expect(ranges("copy", row: row).isEmpty)
  }
}
