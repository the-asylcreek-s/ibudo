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

  @Test
  func hiddenActionIDsMatchOnlyWhenTypedAsIDs() {
    let gitSidebar = RootSearchRowFixture.action(
      actionID: "workspace_tab.toggle_git_sidebar", title: "Toggle Git Sidebar")
    // `split` used to spell itself through work·s·p·ace_tab.togg·l·e_g·i·t.
    #expect(RootSearchFuzzy.score(query: "split", row: gitSidebar) == nil)
    #expect(RootSearchFuzzy.score(query: "git_sidebar", row: gitSidebar) == nil)
    #expect(RootSearchFuzzy.score(query: "workspace_tab.toggle_git_sidebar", row: gitSidebar) == 980)
    #expect(RootSearchFuzzy.score(query: "workspace_tab.toggle", row: gitSidebar) == 950)
  }

  @Test
  func commandKeywordsMatchWhatTheTitleDoesNotSay() throws {
    let copyFiles = ActionDescriptor(
      id: "ssh.upload_files", title: "Copy Files…", keywords: ["upload"], category: .ssh,
      context: .workspace, payloadSchema: .empty, sideEffects: [], requiresConfirmation: false,
      recordsActivity: false, availability: { _, _ in .available },
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) })
    let source = ActionRootSearchSource(
      registry: try ActionRegistry(descriptors: [copyFiles]), shortcutLabels: [:])
    let rows = source.rows(context: .empty)
    #expect(ids("upload", rows: rows) == ["action:ssh.upload_files"])
  }

  @Test(arguments: [
    ("focus split up", "pane.focus_up"), ("move split down", "pane.move_down"),
    ("toggle maximize", "pane.toggle_maximize"), ("next workspace tab", "workspace_tab.next"),
    ("changed files", "git.diff_pane.toggle_file_rail"), ("next hunk", "git.diff_pane.next_hunk"),
    ("rebuild indexes", "diagnostics.rebuild_indexes"),
    ("reset file search", "diagnostics.reset_file_search_index"),
    ("focus webview", "browser.focus_webview"),
  ])
  func renamedCommandsStillAnswerToTheirOldWords(query: String, actionID: String) throws {
    let source = ActionRootSearchSource(
      registry: try ActionRegistry.builtIns(), shortcutLabels: [:],
      availability: { _, _ in .available })
    let found = ids(RootSearchQuery(query), rows: source.rows(context: .empty))
    #expect(found.first == "action:\(actionID)")
  }

  @Test(arguments: ["tgs", "togsid", "tgsb", "toggle git"])
  func titleLetterRunsStartAtWords(query: String) {
    let gitSidebar = RootSearchRowFixture.action(
      actionID: "workspace_tab.toggle_git_sidebar", title: "Toggle Git Sidebar")
    #expect(RootSearchFuzzy.score(query: query, row: gitSidebar) != nil)
  }

  @Test
  func titleLettersStartingMidWordDoNotMatch() {
    let focusRight = RootSearchRowFixture.action(
      actionID: "pane.focus_right", title: "Focus Right Split", subtitle: nil)
    let snippets = RootSearchRowFixture.action(
      actionID: "workspace_tab.toggle_snippets_sidebar", title: "Toggle Snippets Sidebar",
      subtitle: nil)
    // g·i·t in "ri·g·ht spl·it" and "to·g·gle sn·i·ppe·t·s".
    #expect(RootSearchFuzzy.score(query: "git", row: focusRight) == nil)
    #expect(RootSearchFuzzy.score(query: "git", row: snippets) == nil)
    let gitSidebar = RootSearchRowFixture.action(
      actionID: "workspace_tab.toggle_git_sidebar", title: "Toggle Git Sidebar", subtitle: nil)
    let match = RootSearchFuzzy.match(query: "tgs", row: gitSidebar)
    #expect(match?.ranges.map(\.location) == [0, 7, 11])
  }

  @Test
  func hiddenCommandCategoriesRankBelowTitles() {
    let diffPane = RootSearchRowFixture.action(
      actionID: "git.open_diff_pane", title: "Open Diff Pane", subtitle: "Git",
      actionCategory: .git)
    let gitSidebar = RootSearchRowFixture.action(
      actionID: "workspace_tab.toggle_git_sidebar", title: "Toggle Git Sidebar",
      subtitle: "Tab", actionCategory: .workspaceTab)
    #expect(RootSearchFuzzy.score(query: "git", row: diffPane) == 600)
    #expect(RootSearchFuzzy.score(query: "git", row: gitSidebar) == 700)
  }

  @Test
  func lettersThatAllStartWordsRankFirst() {
    let rows = ["Files", "Git", "Snippets"].map { name in
      RootSearchRowFixture.action(
        actionID: ActionID("workspace_tab.toggle_\(name.lowercased())_sidebar"),
        title: "Toggle \(name) Sidebar")
    }
    #expect(ids("tgs", rows: rows).first == rows[1].id)
  }
}
