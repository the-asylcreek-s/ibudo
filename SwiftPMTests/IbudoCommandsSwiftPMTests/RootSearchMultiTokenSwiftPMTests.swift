import IbudoCommands
import IbudoCore
import Testing

struct RootSearchMultiTokenSwiftPMTests {
  private static let paletteScope = RootSearchRowFixture.file(
    "IbudoCommands/RootSearch/PaletteScope.swift")
  private static let files = PaletteScopes.scope(id: "files")

  private func ids(_ query: RootSearchQuery, rows: [RootSearchRow], scope: PaletteScope? = nil)
    -> [String]
  {
    RootSearchEngine().search(
      query, rows: rows, usage: [:], context: .empty, limit: 50, scope: scope
    ).sections.flatMap(\.rows).map(\.id)
  }

  @Test
  func queriesAreTrimmedBeforeSearching() {
    #expect(RootSearchQuery(" \tPalette Scope \n").rawValue == "Palette Scope")
    #expect(RootSearchQuery("   ").rawValue.isEmpty)
    let row = Self.paletteScope
    #expect(ids("  palette  ", rows: [row], scope: Self.files) == [row.id])
  }

  @Test(arguments: ["palette scope", "scope palette", "rootsearchpal", "commands search scope"])
  func filesMatchWordsAndSubsequencesAcrossThePath(query: String) {
    let row = Self.paletteScope
    #expect(ids(RootSearchQuery(query), rows: [row], scope: Self.files) == [row.id])
  }

  @Test(arguments: ["palette zzzz", "zzzz palette", "palette scope zz"])
  func everyTokenMustMatch(query: String) {
    #expect(ids(RootSearchQuery(query), rows: [Self.paletteScope], scope: Self.files).isEmpty)
  }

  @Test
  func tokensUnderTwoCharactersAreDropped() {
    let row = Self.paletteScope
    #expect(ids("palette z", rows: [row], scope: Self.files) == [row.id])
    #expect(ids("p s", rows: [row], scope: Self.files).isEmpty)
  }

  @Test
  func basenameMatchesRankAboveMatchesOnlyInTheDirectory() {
    let inBasename = RootSearchRowFixture.file("Docs/scope-notes.md")
    let inDirectory = RootSearchRowFixture.file("scope/Docs/notes.md")
    #expect(
      ids("scope notes", rows: [inDirectory, inBasename], scope: Self.files)
        == [inBasename.id, inDirectory.id])
  }

  @Test
  func phrasesThatAlreadyMatchKeepTheirScore() {
    let row = RootSearchRowFixture.action(actionID: "settings.open", title: "Open Settings")
    let result = RootSearchEngine().search(
      "open settings", rows: [row], usage: [:], context: .empty, limit: 5)
    #expect(result.sections.flatMap(\.rows).map(\.score) == [1_000])
  }

  @Test
  func commandsMatchWordsInAnyOrderButNotNoise() {
    let split = RootSearchRowFixture.action(actionID: "pane.split_right", title: "Split Pane Right")
    let close = RootSearchRowFixture.action(actionID: "pane.close", title: "Close Pane")
    #expect(ids("pane split", rows: [split, close]) == [split.id])
    #expect(ids("zz qq", rows: [split, close]).isEmpty)
  }

  @Test
  func commandSubtitlesAreNotSearchedAsPaths() {
    let row = RootSearchRowFixture.action(
      actionID: "x.copy", title: "Copy", subtitle: "Diagnostics")
    #expect(ids("dgnstc", rows: [row]).isEmpty)
  }

  /// A path with a space can spell a multi-word query letter by letter; that loose match must not
  /// stand in for matching the words.
  @Test
  func multiWordQueriesAreScoredByWordsEvenWhenThePathSpellsThem() {
    let row = RootSearchRowFixture.file("My Project/foo/bar.swift")
    #expect((RootSearchFuzzy.score(query: "my bar", row: row) ?? 0) >= 700)
  }

  /// Short words spell themselves inside long action IDs, so words skip the action-ID subsequence.
  @Test
  func wordsDoNotMatchThroughActionIDSubsequences() {
    let row = RootSearchRowFixture.action(actionID: "settings.open_preferences", title: "Open Settings")
    #expect(RootSearchFuzzy.score(query: "sp se", row: row) == nil)
    #expect(RootSearchFuzzy.score(query: "open pref", row: row) != nil)
  }
}
