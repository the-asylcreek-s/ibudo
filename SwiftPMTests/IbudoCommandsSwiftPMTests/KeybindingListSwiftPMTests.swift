import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct KeybindingListSwiftPMTests {
  private let leader = ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-."))

  @Test
  func anEmptyKeymapOffersEveryActionThatNeedsNoDetails() throws {
    let registry = try registry()
    let rows = try rows([])

    let simple = registry.allDescriptors().filter(ShortcutKeymapEligibility.runsWithoutDetails)
    #expect(simple.count == 140)
    #expect(
      rows.map(\.actionID.rawValue).sorted()
        == (simple.map(\.id.rawValue)
        + Array(repeating: "workspace_tab.goto", count: 10)
        + Array(repeating: "pane.focus_in_slot", count: 9)).sorted())
    #expect(rows.allSatisfy { $0.entry == nil })
  }

  @Test
  func eachNumberHasARowInOrderWithOrWithoutKeys() throws {
    let titles = (1...9).map { "Go to Tab \($0)" } + ["Go to Last Tab"]
    func tabs(_ entries: [KeymapBindingEntry]) throws -> [KeybindingRow] {
      try rows(entries).filter { $0.actionID == "workspace_tab.goto" }
    }

    let standard = try tabs(IbudoKeymap.defaults.bindingEntries)
    #expect(standard.map(\.title) == titles)
    #expect(standard[2].display(leader: leader)?.strokes == [["⌘", "3"]])

    let some = try tabs([goto("cmd-j", 0), goto("cmd-3", 3), goto("cmd-e", 3), goto("cmd-1", 1)])
    #expect(some.map(\.title) == titles.prefix(3) + ["Go to Tab 3"] + titles.dropFirst(3))
    #expect(
      some.map { $0.entry != nil } == [true, false, true, true] + Array(repeating: false, count: 6)
        + [true])
    #expect(Set(some.map(\.id)).count == some.count)
    #expect(
      try rows([]).filter { $0.actionID == "pane.focus_in_slot" }.first?.title
        == "Go to Pane 1 in Current Slot")
  }

  @Test
  func eachProgramHasARowInOrderWithOrWithoutKeys() throws {
    let programs = [
      TerminalProgram(id: "codex", name: "Codex", command: "codex"),
      TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit"),
    ]
    let found = try rows(
      [
        regular("cmd-k", "program.open", ["program": .string("gone")]),
        regular("cmd-l", "program.open", ["program": .string("lazygit")]),
        regular(
          "cmd-j", "program.open", ["program": .string("codex"), "place": .string("tab")]),
      ], programs: programs
    ).filter { $0.actionID == "program.open" }

    #expect(
      found.map(\.title)
        == ["Open Codex (New Tab)", "Open Codex", "Open Lazygit", "Open gone"])
    #expect(found.map { $0.entry != nil } == [true, false, true, true])
    #expect(found.allSatisfy { $0.topic == .programs })
    #expect(Set(found.map(\.id)).count == found.count)
  }

  @Test
  func theDefaultsAllWork() throws {
    #expect(try rows(IbudoKeymap.defaults.bindingEntries).allSatisfy { $0.problem == nil })
  }

  @Test
  func anActionOffersThePlacesWhereItCanWork() throws {
    func places(_ actionID: ActionID) throws -> String {
      let row = try #require(rows([]).first { $0.actionID == actionID }, "\(actionID)")
      return row.places(with: row.defaultPlace).map(\.placeName).joined(separator: ", ")
    }
    let panes = "Everywhere, Panes, Terminals, SSH terminals, Browser, File previews, Diffs"

    #expect(try places("pane.focus_down") == panes)
    #expect(try places("browser.reload") == "Browser")
    #expect(try places("browser.open_url") == panes)
    #expect(try places("file_tree.toggle_noise") == "Files panel")
    #expect(try places("git.diff_pane.next_hunk") == "Diffs")
    #expect(try places("git.commit") == panes + ", Git panel")
    #expect(try places("composer.send") == panes + ", Composer")
    #expect(try places("terminal.dock_floating_pane_right") == "Floating pane")
    #expect(try places("popup.put_back") == "Popups")
    #expect(try places("popup.minimise") == "Everywhere")

    let elsewhere = try #require(
      rows([regular("cmd-r", "browser.reload")]).first { $0.entry != nil })
    #expect(elsewhere.places(with: .workspace) == [.browserPane, .workspace])
    #expect(elsewhere.shows(.workspace))
    #expect(!elsewhere.shows(.browserPane))
  }

  /// Every default sits in a place its own row offers.
  @Test
  func theDefaultsAreInOfferedPlaces() throws {
    for row in try rows(IbudoKeymap.defaults.bindingEntries) {
      guard let context = row.context else { continue }
      #expect(
        row.places(with: context).map(\.placeName)
          == row.places(with: row.defaultPlace).map(\.placeName),
        "\(row.title)")
    }
  }

  @Test
  func anActionHasARowForEachKeybindingAndNoneForNull() throws {
    let rows = try bound([
      regular("cmd-t", "workspace_tab.create"),
      regular("cmd-e", "workspace_tab.create", in: .pane),
      .regular(KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-w"), value: .disabled)),
    ])

    #expect(rows.map(\.title) == ["New Tab", "New Tab"])
    #expect(rows.map(\.context) == [.workspace, .pane])
    #expect(Set(rows.map(\.id)).count == 2)
  }

  @Test(arguments: [
    (KeymapContext.floatingPane, "leader keys don't work in the floating pane"),
    (.popup, "leader keys don't work in a popup"),
  ])
  func aLeaderSequenceInAPaneWindowIsNotWorking(context: KeymapContext, message: String) throws {
    let rows = try bound([
      .leader(
        LeaderKeymapBinding(
          context: context, sequence: LeaderSequence(keys: ["d"]),
          value: .action("terminal.dock_floating_pane", payload: [:])))
    ])

    #expect(rows.map(\.problemText) == ["Not working: \(message)"])
  }

  @Test(arguments: [
    (KeymapContext.floatingPane, "this action doesn't work in the floating pane"),
    (.popup, "this action doesn't work in a popup"),
  ])
  func aMainWindowActionInAPaneWindowIsNotWorking(context: KeymapContext, message: String) throws {
    let rows = try bound([
      regular("cmd-j", "pane.split_right", in: context),
      regular("cmd-k", "input.send_key", ["key": .string("alt-z")], in: context),
    ])

    #expect(rows.compactMap(\.problemText) == ["Not working: \(message)"])
  }

  @Test
  func anActionThatNeedsDetailsShowsOnceItHasThem() throws {
    let all = try rows([
      regular("cmd-k", "input.send_key", ["key": .string("alt-z")], in: .terminalPane)
    ])
    let sent = try #require(all.first { $0.entry != nil })

    #expect(sent.topic == .sendKeys)
    #expect(sent.title == "Send ⌥z")
    #expect(sent.accessibilityLabel(leader: leader) == "Send Option Z, Terminals, Command K")
    #expect(all.contains { $0.actionID == "workspace_tab.create" && $0.entry == nil })
    #expect(!all.contains { $0.actionID == "tool.nvim.open_file" })
  }

  @Test
  func theSameKeysInOverlappingPlacesMarkBothRows() throws {
    let rows = try bound([
      regular("cmd-t", "workspace_tab.create"),
      regular("cmd-t", "pane.close", in: .pane),
      leaderEntry(["w"], "workspace.create"),
      leaderEntry(["w"], "workspace.next", in: .pane),
    ])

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
    let rows = try bound([
      regular("ctrl-.", "workspace_tab.create"),
      leaderEntry(["w"], "workspace.create"),
      leaderEntry(["n"], "workspace.next"),
    ])

    #expect(
      problems(rows) == [
        "New Tab": "Not working: ⌃. is the leader key",
        "New Workspace": "Not working: ⌃. also runs New Tab",
        "Next Workspace": "Not working: ⌃. also runs New Tab",
      ])
  }

  @Test
  func anUnusableLineSaysWhy() throws {
    let rows = try bound([
      regular("cmd-e", "pane.nope"),
      regular("cmd-y", "workspace_tab.create", ["extra": .bool(true)]),
      regular("cmd-u", "diagnostics.reset_session_restore"),
      regular("cmd-i", "workspace.create", in: .settings),
      leaderEntry(["x"], "workspace.next", in: .commandPalette),
    ])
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

  private func registry() throws -> ActionRegistry {
    try ActionRegistry.builtIns(
      shellActions: .unavailable,
      remoteToolDescriptors: RemoteToolActions.descriptors { _ in })
  }

  private func rows(_ entries: [KeymapBindingEntry], programs: [TerminalProgram] = []) throws
    -> [KeybindingRow]
  {
    let keymap = IbudoKeymap(bindingEntries: entries)
    let registry = try registry()
    let build = EffectiveShortcutMap.build(
      keymap: keymap, configuredLeader: leader, registry: registry)
    return KeybindingList(
      keymap: keymap, registry: registry, programs: programs, diagnostics: build.diagnostics,
      conflicts: build.conflictDiagnostics
    ).rows
  }

  private func bound(_ entries: [KeymapBindingEntry]) throws -> [KeybindingRow] {
    try rows(entries).filter { $0.entry != nil }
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
