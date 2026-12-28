import IbudoCommands
import IbudoCore
import Testing

struct PaletteScopeSwiftPMTests {
  private static let everything = PaletteScopeFacts(hasRepository: true, hasFileSource: true)

  @Test
  func scopeRowsNeedAPrefixOfTwoCharactersAndData() {
    func titles(_ query: String, _ facts: PaletteScopeFacts) -> [String] {
      PaletteScopes.rows(matching: RootSearchQuery(query), facts: facts).map(\.title)
    }

    expectEqual(titles("", Self.everything), [])
    expectEqual(titles("b", Self.everything), [])
    expectEqual(titles("BRA", Self.everything), ["Branches"])
    expectEqual(titles("co", Self.everything), ["Commands"])
    expectEqual(titles("ranch", Self.everything), [])
    expectEqual(titles("bra", PaletteScopeFacts(hasRepository: false, hasFileSource: true)), [])
    expectEqual(titles("fi", PaletteScopeFacts(hasRepository: true, hasFileSource: false)), [])

    let row = PaletteScopes.rows(matching: "fi", facts: Self.everything)[0]
    expectEqual(row.kind, .scope)
    expectEqual(row.primaryAction.actionID, "palette.scope.files")
  }

  @Test
  func scopesFilterTheEngineAndExplainAnEmptyList() {
    let command = RootSearchRowFixture.action(title: "Branch Settings")
    let branch = RootSearchRow(
      id: "branch:main", kind: .gitBranch, title: "main", subtitle: nil, category: "Git",
      typeLabel: "Branch", actionID: nil,
      primaryAction: RootSearchAction(title: "Switch", actionID: nil, enabled: true),
      secondaryActions: [])
    let branches = PaletteScopes.scope(id: "branches")!

    let sections = RootSearchEngine().search(
      "", rows: [command, branch], usage: [:], context: .empty, limit: 50, scope: branches
    ).sections

    expectEqual(sections.flatMap(\.rows).map(\.id), ["branch:main"])
    expectEqual(branches.emptyMessage(PaletteScopeFacts()), "Not in a git repository")
    expectEqual(branches.emptyMessage(Self.everything), "No matching branches")
    let loading = PaletteScopeFacts(hasRepository: true, loadingScopeIDs: ["branches"])
    expectEqual(branches.emptyMessage(loading), "Loading…")
    expectEqual(
      branches.emptyMessage(PaletteScopeFacts(loadingScopeIDs: ["branches"])),
      "Not in a git repository")
  }

  @Test
  func aFailedLoadExplainsItselfInsteadOfLoading() {
    let pullRequests = PaletteScopes.scope(id: "pull_requests")!
    let loading = PaletteScopeFacts(
      hasGitHubRepository: true, loadingScopeIDs: ["pull_requests"])
    expectEqual(pullRequests.emptyMessage(loading), "Loading…")

    var failed = loading
    failed.failedScopeReasons["pull_requests"] = "GitHub is unreachable"
    expectEqual(pullRequests.emptyMessage(failed), "GitHub is unreachable")

    // Missing data still wins over a stale failure.
    failed.hasGitHubRepository = false
    expectEqual(pullRequests.emptyMessage(failed), "Not in a GitHub repository")
  }

  @Test
  func filesAppearOnlyInTheFilesScope() {
    let switchToBase = RootSearchRowFixture.action(
      actionID: "workspace.switch_base", title: "Switch to base")
    let file = RootSearchRowFixture.file("Sources/BaseView.swift")
    let engine = RootSearchEngine()
    func ids(_ query: RootSearchQuery, scope: PaletteScope?, usage: [ActionID: Int] = [:])
      -> [String]
    {
      engine.search(
        query, rows: [switchToBase, file], usage: usage, context: .empty, limit: 50,
        separatelyRankedFiles: [file], scope: scope
      ).sections.flatMap(\.rows).map(\.id)
    }

    expectEqual(ids("base", scope: nil), [switchToBase.id])
    expectEqual(ids("base", scope: PaletteScopes.scope(id: "files")), [file.id])
    // A used file would otherwise fill the Recent section of the unscoped list.
    expectEqual(ids("", scope: nil, usage: [file.usageID: 100]), [switchToBase.id])
  }

  @Test
  func registryHoldsUniqueScopesWhoseRowsAreTheirOwn() {
    let scopes = PaletteScopes.all
    expectEqual(Set(scopes.map(\.id)).count, scopes.count)
    expectEqual(Set(scopes.map(\.actionID)).count, scopes.count)

    // Every scope row carries its own scope's action; "co" offers Commands before Comments.
    var facts = PaletteScopeFacts(
      hasRepository: true, hasFileSource: true, hasGitHubRepository: true)
    facts.remoteCount = 1
    facts.hasSnippets = true
    facts.hasPrograms = true
    facts.hasSSHProfiles = true
    facts.hasTmux = true
    facts.hasComments = true
    expectEqual(
      PaletteScopes.rows(matching: "co", facts: facts).map(\.title), ["Commands", "Comments"])
    expectEqual(
      scopes.map {
        PaletteScopes.rows(matching: RootSearchQuery($0.title), facts: facts).first?.primaryAction
          .actionID
      },
      scopes.map { Optional($0.actionID) })

    // The source-backed scopes hide their row without data and say why; Workspaces always has data.
    func reason(_ id: String) -> String? {
      PaletteScopes.scope(id: id)?.unavailableReason(PaletteScopeFacts())
    }
    expectEqual(reason("snippets"), "No snippets yet")
    expectEqual(reason("programs"), "No programs yet")
    expectEqual(reason("ssh"), "No SSH profiles")
    expectEqual(reason("tmux"), "No tmux session in this pane")
    expectEqual(reason("comments"), "No comments in this tab")
    expectEqual(reason("workspaces"), nil)
  }

  @Test
  func commandsScopeLeavesOutRowsThatHaveTheirOwnScope() {
    let commands = PaletteScopes.scope(id: "commands")!
    let rows = [
      "pane.close", "workspace.select", "servers.turn_on", RemoteToolActions.selectTmux.rawValue,
    ].map { RootSearchRowFixture.action(actionID: ActionID($0)) }

    expectEqual(rows.filter(commands.accepts).map(\.id), ["action:pane.close"])
  }

  @Test
  func stepStateEntersAndBacksOut() {
    let files = PaletteScopes.scope(id: "files")!
    var state = PaletteStepState()

    state.enter(files, from: "fil")
    expectEqual(state.scope?.id, "files")
    #expect(state.escapeBacksOut)
    expectEqual(state.back(), "fil")
    expectEqual(state, PaletteStepState())

    state.enter(files, from: "ignored", byBinding: true)
    #expect(!state.escapeBacksOut)
    expectEqual(state.back(), "")
  }
}
