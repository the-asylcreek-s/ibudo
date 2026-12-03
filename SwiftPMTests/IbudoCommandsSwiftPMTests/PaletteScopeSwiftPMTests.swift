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
  func commandsScopeLeavesOutRowsThatHaveTheirOwnScope() {
    let commands = PaletteScopes.scope(id: "commands")!
    let rows = [
      "pane.close", "workspace.select", "servers.turn_on", "tool.tmux.select_window",
      RemoteToolActions.selectTmux.rawValue,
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
