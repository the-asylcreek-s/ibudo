import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct KeybindingListSwiftPMTests {
  private let leader = ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-."))

  @Test
  func anEmptyKeymapOffersEveryActionThatNeedsNoDetails() throws {
    let registry = try registry()
    let rows = try results([], .allActions).sections.flatMap(\.rows)

    let simple = registry.allDescriptors().filter(ShortcutKeymapEligibility.runsWithoutDetails)
    #expect(simple.count == 107)
    #expect(
      rows.map(\.actionID.rawValue).sorted()
        == (simple.map(\.id.rawValue) + [
          "workspace_tab.goto", "workspace_tab.goto", "pane.focus_in_slot",
        ]).sorted())
    #expect(rows.allSatisfy { $0.context == nil })
    #expect(rows.filter(\.isNumbered).map(\.title) == ["Go to Tab 1–9", "Focus Pane in Split 1–9"])
  }

  @Test
  func theDefaultsHaveOneRowForEachRunOfNineNumbers() throws {
    let rows = try results(IbudoKeymap.defaults.bindingEntries).sections.flatMap(\.rows)
    let goto = rows.filter { $0.actionID == "workspace_tab.goto" }

    #expect(goto.map(\.title) == ["Go to Tab 1–9", "Go to Last Tab"])
    #expect(goto.map(\.entries.count) == [9, 1])
    #expect(goto.first?.display(leader: leader)?.strokes == [["⌘", "1–9"]])
    #expect(rows.first { $0.actionID == "pane.focus_in_slot" }?.entries.count == 9)
    #expect(rows.allSatisfy { $0.problem == nil })
  }

  @Test
  func fourConsecutiveNumbersMakeARowNamedAfterThem() throws {
    let three = try titles((1...3).map { goto("cmd-\($0)", $0) })
    #expect(three == ["Go to Tab 1", "Go to Tab 2", "Go to Tab 3"])

    let shifted = try results(
      ["!", "@", "#", "$"].enumerated().map { goto("cmd-shift-\($0.element)", $0.offset + 1) }
    ).sections.flatMap(\.rows)
    #expect(shifted.map(\.title) == ["Go to Tab 1–4"])
    #expect(shifted.first?.display(leader: leader)?.strokes == [["⇧", "⌘", "1–4"]])

    #expect(try titles((2...9).map { goto("cmd-\($0)", $0) }) == ["Go to Tab 2–9"])
    #expect(
      try titles([1, 2, 3, 4, 6].map { goto("cmd-\($0)", $0) })
        == ["Go to Tab 1–4", "Go to Tab 6"])
  }

  @Test
  func anActionHasARowForEachKeybindingAndNoneForNull() throws {
    let rows = try results([
      regular("cmd-t", "workspace_tab.create"),
      regular("cmd-e", "workspace_tab.create", in: .pane),
      .regular(KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-w"), value: .disabled)),
    ]).sections.flatMap(\.rows)

    #expect(rows.map(\.title) == ["New Tab", "New Tab"])
    #expect(rows.map(\.context) == [.workspace, .pane])
    #expect(Set(rows.map(\.id)).count == 2)
  }

  @Test
  func onlyAllActionsShowsUnboundActionsAndDetailsShowOnceBound() throws {
    let entries = [regular("cmd-k", "input.send_key", ["key": .string("alt-z")], in: .terminalPane)]
    let bound = try results(entries)
    let all = try results(entries, .allActions).sections.flatMap(\.rows)

    #expect(bound.sections.map(\.topic) == [.sendKeys])
    #expect(bound.sections.first?.rows.map(\.title) == ["Send ⌥Z"])
    #expect(
      bound.sections.first?.rows.first?.accessibilityLabel(leader: leader)
        == "Send Option Z, Terminals, Command K")
    #expect(all.contains { $0.actionID == "workspace_tab.create" && $0.context == nil })
    #expect(!all.contains { $0.actionID == "tool.nvim.open_file" })
  }

  @Test
  func sendKeysHasASectionWithNothingInIt() throws {
    for search in ["", "send", "keys"] {
      let found = try results([], search: search).sections
      #expect(found.map(\.topic) == [.sendKeys], "\(search)")
      #expect(found.first?.rows == [], "\(search)")
    }
    #expect(try results([], search: "reload").sections == [])
  }

  @Test
  func searchMatchesNameTopicAndPlaceAndCountsUnboundMatches() throws {
    let entries = [
      regular("cmd-r", "browser.reload", in: .browserPane),
      leaderEntry(["f", "r"], "palette.scope.pull_requests"),
    ]
    func found(_ search: String) throws -> [String] {
      try results(entries, search: search).sections.flatMap(\.rows).map(\.title)
    }

    #expect(try found("relo") == ["Reload"])
    #expect(try found("palette") == ["Search Pull requests"])
    #expect(try found("everywhere") == ["Search Pull requests"])
    let browser = try results(entries, search: "browser")
    let allBrowser = try results(entries, .allActions, search: "browser")
    #expect(browser.sections.flatMap(\.rows).count == 1)
    #expect(browser.moreWithoutKeybinding == allBrowser.sections.flatMap(\.rows).count - 1)
    #expect(browser.moreWithoutKeybinding > 0)
    #expect(allBrowser.moreWithoutKeybinding == 0)
    #expect(try results(entries).moreWithoutKeybinding == 0)
  }

  @Test
  func theSameKeysInOverlappingPlacesMarkBothRows() throws {
    let rows = try results([
      regular("cmd-t", "workspace_tab.create"),
      regular("cmd-t", "pane.close", in: .pane),
      leaderEntry(["w"], "workspace.create"),
      leaderEntry(["w"], "workspace.next", in: .pane),
    ]).sections.flatMap(\.rows)

    #expect(
      problems(rows) == [
        "New Workspace": "Not working: same keys as Next Workspace",
        "Next Workspace": "Not working: same keys as New Workspace",
        "New Tab": "Not working: same keys as Close Pane",
        "Close Pane": "Not working: same keys as New Tab",
      ])
  }

  @Test
  func aLeaderKeyClashMarksTheKeybindingAndItsSequences() throws {
    let rows = try results([
      regular("ctrl-.", "workspace_tab.create"),
      leaderEntry(["w"], "workspace.create"),
      leaderEntry(["n"], "workspace.next"),
    ]).sections.flatMap(\.rows)

    #expect(
      problems(rows) == [
        "New Tab": "Not working: ⌃. is the leader key",
        "New Workspace": "Not working: ⌃. also runs New Tab",
        "Next Workspace": "Not working: ⌃. also runs New Tab",
      ])
  }

  @Test
  func anUnusableLineSaysWhy() throws {
    let rows = try results([
      regular("cmd-e", "pane.nope"),
      regular("cmd-y", "workspace_tab.create", ["extra": .bool(true)]),
      regular("cmd-u", "diagnostics.reset_session_restore"),
      regular("cmd-i", "workspace.create", in: .settings),
      leaderEntry(["x"], "workspace.next", in: .commandPalette),
    ]).sections.flatMap(\.rows)
    let found = problems(rows)

    #expect(rows.first { $0.actionID == "pane.nope" }?.topic == .ibudo)

    #expect(found["pane.nope"] == "Not working: ibùdó has no action called pane.nope")
    #expect(found["New Tab"] == "Not working: its details are wrong")
    #expect(found["New Workspace"] == "Not working: keybindings don't work in Settings")
    #expect(
      found["Next Workspace"] == "Not working: keybindings don't work in the command palette")
    #expect(
      rows.first { $0.actionID == "diagnostics.reset_session_restore" }?.problemText
        == "Not working: this action can't have a keybinding")
  }

  @Test
  func aNumberedRowNamesTheOneBrokenKey() throws {
    let rows = try results(
      (1...4).map { goto("cmd-\($0)", $0) } + [regular("cmd-3", "pane.close", in: .pane)]
    ).sections.flatMap(\.rows)

    #expect(
      rows.first { $0.isNumbered }?.problemText == "⌘3 not working: same keys as Close Pane")
  }

  private func registry() throws -> ActionRegistry {
    try ActionRegistry.builtIns(
      shellActions: .unavailable,
      remoteToolDescriptors: RemoteToolActions.descriptors { _ in })
  }

  private func results(
    _ entries: [KeymapBindingEntry], _ filter: KeybindingFilter = .withKeybinding,
    search: String = ""
  ) throws -> KeybindingResults {
    let keymap = IbudoKeymap(bindingEntries: entries)
    let registry = try registry()
    let build = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: leader, registry: registry)
    return KeybindingList(
      keymap: keymap, registry: registry, diagnostics: build.diagnostics,
      conflicts: build.conflictDiagnostics
    ).results(filter: filter, search: search)
  }

  private func titles(_ entries: [KeymapBindingEntry]) throws -> [String] {
    try results(entries).sections.flatMap(\.rows).map(\.title)
  }

  private func problems(_ rows: [KeybindingRow]) -> [String: String] {
    Dictionary(
      rows.compactMap { row in row.problemText.map { (row.title, $0) } },
      uniquingKeysWith: { first, _ in first })
  }

  private func regular(
    _ keys: String, _ action: String, _ payload: [String: ActionPayload] = [:],
    in context: KeymapContext = .workspace
  ) -> KeymapBindingEntry {
    .regular(
      KeymapBinding(
        context: context, shortcut: Shortcut(keys),
        value: .action(ActionID(action), payload: payload)))
  }

  private func goto(_ keys: String, _ index: Int) -> KeymapBindingEntry {
    regular(keys, "workspace_tab.goto", ["index": .number(Double(index))])
  }

  private func leaderEntry(
    _ keys: [String], _ action: String, in context: KeymapContext = .workspace
  ) -> KeymapBindingEntry {
    .leader(
      LeaderKeymapBinding(
        context: context, sequence: LeaderSequence(keys: keys),
        value: .action(ActionID(action), payload: [:])))
  }
}
