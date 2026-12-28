import IbudoCommands
import IbudoCore
import Testing

struct PanePaletteScopeSwiftPMTests {
  /// Shaped like the app's pane rows: the subtitle is shown, `searched` is what typing looks at.
  private static func pane(
    _ id: String, title: String, subtitle: String, category: ActionCategory, searched: String
  ) -> RootSearchRow {
    RootSearchRow(
      id: "pane:\(id)", kind: .pane, title: title, subtitle: subtitle, category: category.rawValue,
      typeLabel: RootSearchResultKind.pane.typeLabel, actionID: nil,
      primaryAction: RootSearchAction(title: "Go to Pane", actionID: "pane.reveal", enabled: true),
      secondaryActions: [], searchableText: searched)
  }

  private static let panes = [
    pane(
      "local:shell", title: "ibudo", subtitle: "Current pane · adapt › Tab 2 · ~/Documents/ibudo",
      category: .terminal, searched: "This Mac adapt ~/Documents/ibudo"),
    pane(
      "local:backend", title: "coder-backend", subtitle: "adapt › Tab 2 · projects",
      category: .ssh, searched: "This Mac adapt coder-backend projects"),
    pane(
      "mini:home", title: "home-manager", subtitle: "mini › base › Tab 2 · ~/.config/home-manager",
      category: .terminal, searched: "mini base ~/.config/home-manager"),
    pane(
      "mini:prod", title: "mega-prod", subtitle: "mini › base · ~",
      category: .ssh, searched: "mini base mega-prod ~"),
  ]

  private func results(
    _ query: String, panes: [RootSearchRow] = Self.panes, limit: Int = 500
  ) throws -> [RootSearchRow] {
    let commands = ActionRootSearchSource(
      registry: try ActionRegistry.builtIns(), shortcutLabels: [:],
      availability: { _, _ in .available }
    ).rows(context: .empty)
    return RootSearchEngine().search(
      RootSearchQuery(query), rows: commands + panes, usage: [:], context: .empty, limit: limit
    ).sections.flatMap(\.rows)
  }

  private func paneIDs(_ query: String) throws -> [String] {
    try results(query).filter { $0.kind == .pane }.map(\.id).sorted()
  }

  @Test
  func panesScopeOpensByItsActionAndShowsOnlyPanes() throws {
    let scope = try #require(PaletteScopes.scope(actionID: "palette.scope.panes"))
    let rows = [RootSearchRowFixture.action(title: "New Terminal Pane")] + Self.panes

    let shown = RootSearchEngine().search(
      "", rows: rows, usage: [:], context: .empty, limit: 50, scope: scope
    ).sections.flatMap(\.rows)

    expectEqual(shown.map(\.id), Self.panes.map(\.id))
    expectEqual(scope.emptyMessage(PaletteScopeFacts()), "No matching panes")
  }

  @Test
  func panesJoinThePlainListOnlyOnceSomethingIsTyped() throws {
    expectEqual(try paneIDs(""), [])
    expectEqual(try paneIDs("mega"), ["pane:mini:prod"])
  }

  @Test
  func paneRowsAreFoundByHostWorkspaceAndMacName() throws {
    expectEqual(try paneIDs("coder"), ["pane:local:backend"])
    expectEqual(try paneIDs("adapt"), ["pane:local:backend", "pane:local:shell"])
    expectEqual(try paneIDs("mini"), ["pane:mini:home", "pane:mini:prod"])
    // Numbered tabs and the current mark are only shown.
    expectEqual(try paneIDs("tab 2"), [])
    expectEqual(try paneIDs("current"), [])
  }

  @Test
  func commandsStayAheadOfPanesTheyShareAWordWith() throws {
    #expect(try results("tab").contains { $0.title == "New Tab" })
    expectEqual(try paneIDs("tab"), [])

    for (query, titleWord) in [("terminal", "Terminal"), ("ssh", "SSH"), ("pane", "Pane")] {
      let rows = try results(query)
      let firstPane = try #require(rows.firstIndex { $0.kind == .pane })
      let titled = rows.indices.filter {
        rows[$0].kind == .action && rows[$0].title.contains(titleWord)
      }
      #expect(!titled.isEmpty)
      #expect(titled.allSatisfy { $0 < firstPane }, "\(query)")
    }
    let terminal = try results("terminal")
    let newPane = try #require(terminal.firstIndex { $0.title == "New Terminal Pane in Current Slot" })
    #expect(newPane < (try #require(terminal.firstIndex { $0.kind == .pane })))
  }

  /// A pane matches by its title or folder as strongly as a command does by its title.
  @Test(arguments: ["terminal", "tab", "git", "split", "settings", "sr"])
  func panesNamedLikeACommandComeAfterTheCommands(query: String) throws {
    let named = Self.pane(
      "local:named", title: query, subtitle: "base", category: .terminal, searched: "base")
    let inFolders = (0..<60).map {
      Self.pane(
        "local:\($0)", title: "api", subtitle: "base", category: .terminal,
        searched: "base ~/\(query)/api")
    }

    let rows = try results(query, panes: [named] + inFolders, limit: 50)

    let firstPane = try #require(rows.firstIndex { $0.kind == .pane })
    #expect(firstPane > 0)
    #expect(rows[firstPane...].allSatisfy { $0.kind == .pane })
    expectEqual(rows[firstPane].id, named.id)
  }
}
