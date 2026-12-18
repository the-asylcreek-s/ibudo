import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct RootSearchEngineSwiftPMTests {
  @Test
  func exactPrefixBeatsWeakFrecencyMatch() {
    let rows = [
      Self.row(id: "action:settings.open", title: "Open Settings", actionID: "settings.open"),
      Self.row(
        id: "action:diagnostics.copy_action_context",
        title: "Copy Action Context",
        actionID: "diagnostics.copy_action_context"),
    ]
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery("open"),
      rows: rows,
      usage: ["diagnostics.copy_action_context": 200],
      context: .empty,
      limit: 10
    )

    expectEqual(result.sections.flatMap(\.rows).first?.id, "action:settings.open")
  }

  @Test
  func subsequenceSearchFindsAction() {
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery("cac"),
      rows: [
        Self.row(
          id: "action:diagnostics.copy_action_context",
          title: "Copy Action Context",
          actionID: "diagnostics.copy_action_context")
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    expectEqual(
      result.sections.flatMap(\.rows).map(\.id),
      [
        "action:diagnostics.copy_action_context"
      ])
  }

  @Test
  func titleSubsequenceBeatsFrequentActionIDOnlySubsequence() {
    let result = RootSearchEngine().search(
      RootSearchQuery("splr"),
      rows: [
        Self.row(
          id: "action:workspace_tab.toggle_git_sidebar",
          title: "Toggle Git Sidebar",
          actionID: "workspace_tab.toggle_git_sidebar"),
        Self.row(id: "action:pane.split_right", title: "Split Right", actionID: "pane.split_right"),
      ],
      usage: ["workspace_tab.toggle_git_sidebar": 200],
      context: .empty,
      limit: 10
    )

    expectEqual(result.sections.flatMap(\.rows).first?.id, "action:pane.split_right")
  }

  /// The ID is hidden, so its namespace no longer outranks a title the user can read.
  @Test
  func titlePrefixBeatsHiddenActionIDNamespace() {
    let result = RootSearchEngine().search(
      RootSearchQuery("diag"),
      rows: [
        Self.row(
          id: "action:settings.diagonalize",
          title: "Diagonalize Layout",
          actionID: "settings.diagonalize"),
        Self.row(
          id: "action:diagnostics.copy_action_context",
          title: "Copy Action Context",
          actionID: "diagnostics.copy_action_context"),
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    expectEqual(
      result.sections.flatMap(\.rows).first?.id,
      "action:settings.diagonalize"
    )
  }

  @Test
  func emptyQueryGroupsRecentAndSystemSections() {
    let rows = [
      Self.row(
        id: "action:settings.open",
        title: "Open Settings",
        category: "Navigation",
        actionID: "settings.open"),
      Self.row(
        id: "action:diagnostics.copy_action_context",
        title: "Copy Action Context",
        category: "System",
        actionID: "diagnostics.copy_action_context"),
    ]
    let engine = RootSearchEngine()

    let result = engine.search(
      RootSearchQuery(""),
      rows: rows,
      usage: ["diagnostics.copy_action_context": 50],
      context: .empty,
      limit: 10
    )

    expectEqual(result.sections.map(\.title), ["Recent", "Navigation"])
    expectEqual(result.sections.first?.rows.first?.id, "action:diagnostics.copy_action_context")
    expectFalse(
      result.sections.dropFirst().flatMap(\.rows).contains {
        $0.id == "action:diagnostics.copy_action_context"
      })
  }

  @Test
  func resultLimitAppliesToActiveQuery() {
    let rows = (0..<5).map { index in
      Self.row(
        id: "action:test.\(index)", title: "Test \(index)", actionID: ActionID("test.\(index)"))
    }

    let result = RootSearchEngine().search(
      RootSearchQuery("test"),
      rows: rows,
      usage: [:],
      context: .empty,
      limit: 3
    )

    expectEqual(result.sections.flatMap(\.rows).count, 3)
  }

  @Test
  func equalScoreAndTitleRowsAreOrderedByActionID() {
    let result = RootSearchEngine().search(
      RootSearchQuery("duplicate"),
      rows: [
        Self.row(id: "action:z.duplicate", title: "Duplicate", actionID: "z.duplicate"),
        Self.row(id: "action:a.duplicate", title: "Duplicate", actionID: "a.duplicate"),
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    expectEqual(
      result.sections.flatMap(\.rows).map(\.id),
      ["action:a.duplicate", "action:z.duplicate"]
    )
  }

  @Test
  func resultLimitAppliesToEmptyQueryAcrossSections() {
    let rows = (0..<8).map { index in
      Self.row(
        id: "action:test.\(index)",
        title: "Test \(index)",
        category: index.isMultiple(of: 2) ? "Navigation" : "System",
        actionID: ActionID("test.\(index)")
      )
    }

    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: rows,
      usage: ["test.0": 10],
      context: .empty,
      limit: 3
    )

    expectLessThanOrEqual(result.sections.flatMap(\.rows).count, 3)
  }

  @Test
  func emptyQueryCapsRecentSectionAtFiveRows() {
    let rows = (0..<6).map { index in
      Self.row(
        id: "action:recent.\(index)",
        title: "Recent \(index)",
        category: index.isMultiple(of: 2) ? "Navigation" : "System",
        actionID: ActionID("recent.\(index)")
      )
    }

    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: rows,
      usage: [
        "recent.0": 6,
        "recent.1": 5,
        "recent.2": 4,
        "recent.3": 3,
        "recent.4": 2,
        "recent.5": 1,
      ],
      context: .empty,
      limit: 10
    )

    expectEqual(result.sections.first?.title, "Recent")
    expectEqual(
      result.sections.first?.rows.map(\.id),
      [
        "action:recent.0",
        "action:recent.1",
        "action:recent.2",
        "action:recent.3",
        "action:recent.4",
      ])
    expectEqual(result.sections.dropFirst().flatMap(\.rows).count, 1)
  }

  @Test
  func nilActionIDRowsAreNotRecentRows() {
    let rows = [
      RootSearchRow(
        id: "file:/workspace:README.md",
        kind: .file,
        title: "README.md",
        subtitle: "README.md",
        category: "Files",
        typeLabel: RootSearchResultKind.file.typeLabel,
        actionID: nil,
        context: .workspaceTab,
        primaryAction: RootSearchAction(
          title: "Open File",
          actionID: "file_preview.open",
          enabled: true
        ),
        secondaryActions: []
      ),
      Self.row(
        id: "action:diagnostics.copy_action_context",
        title: "Copy Action Context",
        category: "System",
        actionID: "diagnostics.copy_action_context"
      ),
    ]

    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: rows,
      usage: [
        "": 100,
        "diagnostics.copy_action_context": 10,
      ],
      context: .empty,
      limit: 10
    )

    expectEqual(result.sections.first?.title, "Recent")
    expectEqual(
      result.sections.first?.rows.map(\.id),
      ["action:diagnostics.copy_action_context"]
    )
  }

  @Test
  func unavailableTypedBranchRowsRemainVisibleAndRespectResultLimits() {
    let rows = (0..<3).map { index in
      RootSearchRow(
        id: "git-branch:refs/heads/topic-\(index)",
        kind: .gitBranch,
        title: "topic-\(index)",
        subtitle: "Local branch",
        category: "Git",
        typeLabel: RootSearchResultKind.gitBranch.typeLabel,
        actionID: nil,
        context: .gitPanel,
        primaryAction: RootSearchAction(
          title: "Unavailable",
          actionID: nil,
          enabled: false
        ),
        secondaryActions: []
      )
    }

    let result = RootSearchEngine().search(
      "topic",
      rows: rows,
      usage: [:],
      context: .empty,
      limit: 2
    )

    expectEqual(result.sections.flatMap(\.rows).count, 2)
    expectTrue(result.sections.flatMap(\.rows).allSatisfy { $0.kind == .gitBranch })
  }

  @Test
  func ranksCombinedActionAndSnippetRows() throws {
    let rows = [
      Self.row(
        id: "action:diagnostics.copy_action_context",
        title: "Copy Action Context",
        actionID: "diagnostics.copy_action_context"),
      RootSearchRow(
        id: "snippet:snippet-1",
        kind: .snippet,
        title: "Deploy checklist",
        subtitle: "echo deploy",
        category: "Snippets",
        typeLabel: RootSearchResultKind.snippet.typeLabel,
        actionID: nil,
        context: .workspace,
        primaryAction: RootSearchAction(
          title: "Paste",
          actionID: "snippet.paste",
          payload: ["snippet_id": .string("snippet-1")],
          enabled: true
        ),
        secondaryActions: []
      ),
    ]

    let deployResult = RootSearchEngine().search(
      RootSearchQuery("deploy"),
      rows: rows,
      usage: [:],
      context: .empty,
      limit: 10
    )
    let copyResult = RootSearchEngine().search(
      RootSearchQuery("copy"),
      rows: rows,
      usage: [:],
      context: .empty,
      limit: 10
    )

    expectEqual(deployResult.sections.flatMap(\.rows).map(\.id), ["snippet:snippet-1"])
    expectEqual(
      copyResult.sections.flatMap(\.rows).map(\.id),
      ["action:diagnostics.copy_action_context"]
    )
  }

  @Test
  func activeQueryRowsCarryScoreAndMatchedRanges() {
    let result = RootSearchEngine().search(
      RootSearchQuery("copy"),
      rows: [
        Self.row(
          id: "action:diagnostics.copy_action_context",
          title: "Copy Action Context",
          actionID: "diagnostics.copy_action_context")
      ],
      usage: [:],
      context: .empty,
      limit: 10
    )

    let row = result.sections.flatMap(\.rows).first
    expectEqual(row?.score, 900)
    expectEqual(row?.matchedRanges, [RootSearchMatchRange(location: 0, length: 4)])
  }

  @Test
  func emptyQueryGroupsCurrentSurfaceRows() {
    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: [
        Self.row(
          id: "action:terminal.reload_config", title: "Reload Terminal Config", category: "Navigation",
          actionID: "terminal.reload_config", context: .terminalPane),
        Self.row(
          id: "action:settings.open", title: "Open Settings", category: "Navigation",
          actionID: "settings.open"),
      ],
      usage: [:],
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(
          deliveryTargetPane: PaneActionContext(id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
        ),
        activeContexts: [.terminalPane, .workspace],
        paletteOpen: false
      ),
      limit: 10
    )

    expectEqual(result.sections.map(\.title), ["Pane", "Navigation"])
    expectEqual(result.sections.first?.rows.map(\.id), ["action:terminal.reload_config"])
  }

  @Test
  func emptyQueryGroupsCurrentSurfaceRowsByActionContext() {
    let result = RootSearchEngine().search(
      RootSearchQuery(""),
      rows: [
        Self.row(
          id: "action:stage_changes", title: "Stage Changes", category: "System",
          actionID: "stage_changes", context: .gitPanel),
        Self.row(
          id: "action:settings.open", title: "Open Settings", category: "Navigation",
          actionID: "settings.open", context: .workspace),
      ],
      usage: [:],
      context: RootSearchContext(
        capturedActionContext: ActionContextSnapshot(activePanelMode: .git),
        activeContexts: [.gitPanel, .workspace],
        paletteOpen: false
      ),
      limit: 10
    )

    expectEqual(result.sections.map(\.title), ["Pane", "Navigation"])
    expectEqual(result.sections.first?.rows.map(\.id), ["action:stage_changes"])
  }

  @Test
  func scopedEmptyQueryShowsRecentThenOneResultsSectionInSourceOrder() {
    let commands = PaletteScopes.scope(id: "commands")!
    let rows = [
      Self.row(
        id: "action:terminal.reload_config", title: "Reload Terminal Config", category: "Terminal",
        actionID: "terminal.reload_config", context: .terminalPane),
      Self.row(
        id: "action:settings.open", title: "Open Settings", category: "Navigation",
        actionID: "settings.open"),
      Self.row(
        id: "action:pane.close", title: "Close Pane", category: "Pane", actionID: "pane.close",
        context: .pane),
    ]
    let context = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(),
      activeContexts: [.terminalPane, .pane, .workspace], paletteOpen: false)
    func sections(usage: [ActionID: Int], limit: Int = 10) -> [RootSearchSection] {
      RootSearchEngine().search(
        RootSearchQuery(""), rows: rows, usage: usage, context: context, limit: limit,
        scope: commands
      ).sections
    }

    let withRecent = sections(usage: ["settings.open": 3])
    expectEqual(withRecent.map(\.title), ["Recent", "Results"])
    expectEqual(withRecent[0].rows.map(\.id), ["action:settings.open"])
    expectEqual(withRecent[1].rows.map(\.id), ["action:terminal.reload_config", "action:pane.close"])

    let noRecent = sections(usage: [:])
    expectEqual(noRecent.map(\.title), ["Results"])
    expectEqual(noRecent[0].rows.map(\.id), rows.map(\.id))
    expectEqual(sections(usage: [:], limit: 2).flatMap(\.rows).count, 2)
  }

  @Test
  func topLimitKeepsRankingAndTieBreaksAcrossManyEqualScores() {
    // Equal-scoring rows compete for the last slots; the kept set and order must match a full sort.
    let titles = (0..<40).map { "Item \($0 % 20 + 1) alpha" }
    let rows = titles.enumerated().map { index, title in
      Self.row(id: "action:item.\(index)", title: title, actionID: ActionID("item.\(index)"))
    }
    let usage: [ActionID: Int] = ["item.7": 5, "item.31": 9]

    let limited = RootSearchEngine().search(
      RootSearchQuery("alpha"), rows: rows, usage: usage, context: .empty, limit: 8
    ).sections.flatMap(\.rows).map(\.id)
    let full = RootSearchEngine().search(
      RootSearchQuery("alpha"), rows: rows, usage: usage, context: .empty, limit: 100
    ).sections.flatMap(\.rows).map(\.id)

    expectEqual(limited, Array(full.prefix(8)))
    // Usage ranks first, then the natural title order breaks the remaining ties.
    expectEqual(Array(limited.prefix(2)), ["action:item.31", "action:item.7"])
    expectEqual(limited[2], "action:item.0")
  }

  private static func row(
    id: String,
    title: String,
    category: String = "System",
    actionID: ActionID,
    context: ActionContext = .workspace
  ) -> RootSearchRow {
    RootSearchRowFixture.action(
      actionID: actionID,
      title: title,
      category: category,
      context: context,
      secondaryActions: [RootSearchAction(title: "Actions", actionID: nil, enabled: false)]
    )
  }
}
