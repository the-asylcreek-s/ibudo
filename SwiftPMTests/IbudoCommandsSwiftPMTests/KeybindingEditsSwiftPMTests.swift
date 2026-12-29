import IbudoCommands
import IbudoCore
import Testing

struct KeybindingEditsSwiftPMTests {
  @Test
  func keysAreTakenByTheSameOrAnOverlappingPlaceOnly() throws {
    let tab = entry("cmd-t", "workspace_tab.create")
    let split = entry("cmd-e", "pane.split_down", in: .pane)
    let reload = entry("cmd-r", "browser.reload", in: .browserPane)
    let edits = try edits([tab, split, reload])
    let row = try row(edits, "Split Down")

    let overlapping = edits.change(row, keys: keys("cmd-t"), place: .pane)
    #expect(overlapping.removing == [split, tab])
    #expect(overlapping.taken?.text.hasPrefix("⌘t is already New Tab.") == true)

    let separate = edits.change(row, keys: keys("cmd-r"), place: .pane)
    #expect(separate.removing == [split])
    #expect(separate.adding == [entry("cmd-r", "pane.split_down", in: .pane)])
    #expect(separate.taken == nil)
    #expect(separate.note(returned: []) == "Now ⌘r in Panes, except in Browser.")

    let narrower = edits.change(
      try self.row(edits, "Reload"), keys: keys("cmd-e"), place: .browserPane)
    #expect(narrower.taken == nil)
    #expect(narrower.note(returned: []) == "Now ⌘e in Browser. Split Down keeps ⌘e elsewhere.")
  }

  @Test
  func aBrokenKeybindingClaimsItsOwnKeys() throws {
    let tab = entry("cmd-t", "workspace_tab.create")
    let close = entry("cmd-t", "pane.close", in: .pane)
    let edits = try edits([tab, close])

    let claim = edits.change(try row(edits, "New Tab"), keys: keys("cmd-t"), place: .workspace)

    #expect(claim.taken?.text.hasPrefix("⌘t is already Close Pane.") == true)
    #expect(claim.removing == [close])
    #expect(claim.adding == [])
  }

  @Test
  func aDefaultStaysWhereTheSameKeysMoveToAllPanes() throws {
    let reload = entry("cmd-r", "browser.reload", in: .browserPane)
    let edits = try edits([reload], defaults: [reload])

    let panes = edits.change(try row(edits, "Reload"), keys: nil, place: .pane)

    #expect(panes.removing == [])
    #expect(panes.adding == [entry("cmd-r", "browser.reload", in: .pane)])
    #expect(panes.note(returned: []) == "Now works in Panes.")

    let everywhere = entry("cmd-r", "browser.reload")
    let moved = try self.edits([everywhere], defaults: [reload])
    let back = moved.change(try row(moved, "Reload"), keys: nil, place: .pane)
    #expect(back.removing == [everywhere])
    #expect(back.adding == [entry("cmd-r", "browser.reload", in: .pane), reload])

    let own = entry("cmd-r", "pane.split_down", in: .browserPane)
    let replaced = try self.edits(
      [own, entry("cmd-e", "browser.reload", in: .pane)], defaults: [reload])
    let kept = replaced.change(try row(replaced, "Reload"), keys: keys("cmd-r"), place: .pane)
    #expect(kept.taken == nil)
    #expect(kept.adding == [entry("cmd-r", "browser.reload", in: .pane)])
    #expect(kept.note(returned: []) == "Now ⌘r in Panes, except in Browser.")
  }

  @Test
  func theNoteNamesAPaneWhereADefaultIsBackOrSwitchedOff() throws {
    let reload = entry("cmd-r", "browser.reload", in: .browserPane)
    let everywhere = entry("cmd-r", "browser.reload")
    let split = entry("cmd-e", "pane.split_down", in: .pane)
    let edits = try edits([everywhere, split], defaults: [reload])

    let taken = edits.change(try row(edits, "Split Down"), keys: keys("cmd-r"), place: .pane)

    #expect(taken.removing == [split, everywhere])
    #expect(taken.note(returned: []) == "Now ⌘r in Panes, except in Browser.")

    let override = try self.edits(
      [entry("cmd-r", "pane.split_down", in: .browserPane)], defaults: [reload])
    let moved = override.change(try row(override, "Split Down"), keys: nil, place: .pane)
    #expect(
      moved.note(returned: [reload]) == "Now works in Panes, except in Browser. ⌘r is Reload again."
    )
  }

  @Test
  func everywhereKeysReplaceEveryNarrowHolder() throws {
    let holders = [
      entry("cmd-j", "browser.reload", in: .browserPane),
      entry("cmd-j", "pane.close", in: .terminalPane),
      entry("cmd-j", "composer.copy", in: .composer),
    ]
    let split = entry("cmd-e", "pane.split_down")
    let edits = try edits(holders + [split])

    let proposal = edits.change(
      try row(edits, "Split Down"), keys: keys("cmd-j"), place: .workspace)

    #expect(proposal.removing == [split] + holders)
    let names = bound(edits).map(\.title).filter { $0 != "Split Down" }
    let question = try #require(proposal.taken?.text)
    #expect(names.count == 3)
    #expect(question.hasPrefix("⌘j is already "))
    #expect(question.hasSuffix(" and 1 more."))
  }

  @Test
  func theQuestionSaysWhatReplacingCosts() throws {
    let split = entry("cmd-e", "pane.split_down", in: .pane)
    let onlyOne = try edits([split, entry("cmd-t", "workspace_tab.create")])
    #expect(
      onlyOne.change(try row(onlyOne, "Split Down"), keys: keys("cmd-t"), place: .pane).taken?.text
        == "⌘t is already New Tab. Replacing it leaves that with no keybinding.")

    let another = try edits([
      split, entry("cmd-t", "workspace_tab.create"), entry("cmd-y", "workspace_tab.create"),
    ])
    #expect(
      another.change(try row(another, "Split Down"), keys: keys("cmd-t"), place: .pane).taken?.text
        == "⌘t is already New Tab. Replacing it removes ⌘t everywhere.")
    let everywhere = another.change(
      try row(another, "Split Down"), keys: keys("cmd-t"), place: .workspace)
    #expect(everywhere.taken?.text == "⌘t is already New Tab.")
    #expect(everywhere.taken?.emphasized == ["⌘t", "New Tab"])
  }

  @Test
  func aChangeSendsEntriesBackAsTheyStand() throws {
    let split = entry("cmd-e", "pane.split_down", in: .workspaceTab)
    let edits = try edits([split])
    let row = try row(edits, "Split Down")

    let moved = edits.change(row, keys: keys("cmd-j"), place: .workspace)
    #expect(moved.removing == [split])
    #expect(moved.adding == [entry("cmd-j", "pane.split_down", in: .workspaceTab)])
    #expect(moved.note(returned: []) == "Now ⌘j.")

    let placed = edits.change(row, keys: nil, place: .pane)
    #expect(placed.adding == [entry("cmd-e", "pane.split_down", in: .pane)])
    #expect(placed.note(returned: []) == "Now works in Panes.")

    let another = edits.add(row, keys: keys("cmd-j"), place: .pane)
    #expect(another.removing.isEmpty)
    #expect(another.adding == [entry("cmd-j", "pane.split_down", in: .pane)])

    let removed = edits.remove(row)
    #expect(removed.removing == [split])
    #expect(removed.adding.isEmpty)
    #expect(removed.note(returned: []) == "⌘e removed.")
    #expect(
      removed.note(returned: [entry("cmd-e", "workspace_tab.create")]) == "⌘e is New Tab again.")

    #expect(edits.change(row, keys: keys("cmd-e"), place: .workspace).isEmpty)
    #expect(edits.add(row, keys: keys("cmd-e"), place: .workspace).isEmpty)
  }

  @Test
  func anAddedDefaultIsTheDefaultsOwnEntry() throws {
    let standing = entry("cmd-d", "pane.split_right", in: .workspaceTab)
    let edits = try edits([], defaults: [standing])
    let unbound = try row(edits, "Split Right")

    let proposal = edits.add(unbound, keys: keys("cmd-d"), place: .workspace)

    #expect(proposal.adding == [standing])
  }

  @Test
  func aMovedDefaultResetsToItsKeys() throws {
    let moved = entry("cmd-j", "pane.split_right", in: .pane)
    let standard = entry("cmd-d", "pane.split_right", in: .pane)
    let edits = try edits([moved], defaults: [standard])
    let row = try row(edits, "Split Right")

    let reset = try #require(edits.resets()[row.id])
    #expect(reset.label == "Reset to ⌘d in Panes")
    #expect(reset.accessibilityLabel == "Reset Split Right to Command D in Panes")
    let proposal = try #require(edits.reset(row))
    #expect(proposal.removing == [moved])
    #expect(proposal.adding == [standard])
    #expect(proposal.note(returned: []) == "Back to the default.")

    let off = KeymapBindingEntry.regular(
      KeymapBinding(context: .browserPane, shortcut: Shortcut("cmd-d"), value: .disabled))
    let partly = try self.edits([moved, off], defaults: [standard])
    #expect(
      partly.reset(row)?.note(returned: []) == "Back to the default, except in Browser.")
  }

  @Test
  func aFloatingPaneKeyChangesWithoutNamingItsOnlyPlaceOrTouchingTheMainWindow() throws {
    let split = entry("cmd-d", "pane.split_right")
    let dock = entry("cmd-d", "terminal.dock_floating_pane_right", in: .floatingPane)
    let below = entry("cmd-shift-d", "terminal.dock_floating_pane_down", in: .floatingPane)
    let edits = try edits([split, dock, below], defaults: [dock, below])
    let row = try row(edits, "Dock Floating Pane Below")

    let changed = edits.change(row, keys: keys("cmd-j"), place: .floatingPane)
    #expect(changed.note(returned: []) == "Now ⌘j.")
    let taken = edits.change(row, keys: keys("cmd-d"), place: .floatingPane)
    #expect(taken.removing == [below, dock])
    #expect(taken.taken?.text.hasPrefix("⌘d is already Dock Floating Pane to the Right.") == true)
    let leading = edits.change(
      row, keys: .leaderSequence(LeaderSequence(keys: ["d"])), place: .floatingPane)
    #expect(leading.refusal == "Leader keys don't work in the floating pane. Try another.")

    let moved = try self.edits([split, dock], defaults: [dock, below])
    #expect(moved.resets().values.map(\.label) == ["Reset to ⇧⌘d"])
  }

  @Test
  func aPlaceAloneResetsToDefault() throws {
    let standard = entry("cmd-d", "pane.split_right", in: .pane)
    let edits = try edits([entry("cmd-d", "pane.split_right")], defaults: [standard])
    let row = try row(edits, "Split Right")

    #expect(edits.resets()[row.id]?.label == "Reset to ⌘d in Panes")
    #expect(edits.reset(row)?.note(returned: []) == "Back to the default.")
  }

  @Test
  func aLostDefaultIsNamedOnTheRowThatIsLeft() throws {
    let standard = [
      entry("cmd-p", "palette.scope.files"),
      leader(["f", "f"], "palette.scope.files"),
    ]
    let oneLeft = try edits([standard[1]], defaults: standard)
    let left = try #require(bound(oneLeft).first)
    #expect(oneLeft.resets() == [left.id: try #require(oneLeft.resets()[left.id])])
    #expect(oneLeft.resets()[left.id]?.label == "Reset to ⌘p and ⌃. f f")
    #expect(oneLeft.reset(left)?.removing == [])
    #expect(oneLeft.reset(left)?.adding == [standard[0]])

    let noneLeft = try edits([], defaults: standard)
    let unbound = try row(noneLeft, left.title)
    #expect(noneLeft.resets()[unbound.id]?.label == "Reset to ⌘p and ⌃. f f")

    let three = try edits([], defaults: standard + [entry("cmd-u", "palette.scope.files")])
    #expect(three.resets()[unbound.id]?.label == "Reset to Default")
  }

  @Test
  func anExtraKeybindingResetsByLeaving() throws {
    let standard = entry("cmd-d", "pane.split_right", in: .pane)
    let extra = entry("cmd-j", "pane.split_right", in: .pane)
    let edits = try edits([standard, extra], defaults: [standard])
    let rows = bound(edits)

    #expect(edits.resets().keys.sorted() == [rows[1].id])
    #expect(edits.resets()[rows[1].id]?.label == "Reset to ⌘d in Panes")
    #expect(edits.reset(rows[0])?.removing == [extra])
    #expect(edits.reset(rows[0])?.adding == [])
  }

  @Test
  func eachNumberChangesAndResetsAlone() throws {
    let standard = (0...9).map { goto("cmd-\($0)", $0) }
    let moved = goto("option-3", 3)
    let edits = try edits(standard.filter { $0 != standard[3] } + [moved], defaults: standard)
    let three = try row(edits, "Go to Tab 3")

    #expect(edits.resets().mapValues(\.label) == [three.id: "Reset to ⌘3"])
    #expect(edits.reset(three)?.removing == [moved])
    #expect(edits.reset(three)?.adding == [standard[3]])

    let four = edits.change(try row(edits, "Go to Tab 4"), keys: keys("cmd-j"), place: .workspace)
    #expect(four.removing == [standard[4]])
    #expect(four.adding == [goto("cmd-j", 4)])

    let taken = edits.change(try row(edits, "Go to Tab 4"), keys: keys("cmd-5"), place: .workspace)
    #expect(
      taken.taken?.text
        == "⌘5 is already Go to Tab 5. Replacing it leaves that with no keybinding.")

    let lastRemoved = try self.edits(Array(standard.dropFirst()), defaults: standard)
    let last = try row(lastRemoved, "Go to Last Tab")
    #expect(last.entry == nil)
    #expect(lastRemoved.resets().mapValues(\.label) == [last.id: "Reset to ⌘0"])
    #expect(lastRemoved.reset(last)?.adding == [standard[0]])
    #expect(
      lastRemoved.add(last, keys: keys("cmd-j"), place: .workspace).adding == [goto("cmd-j", 0)])
  }

  @Test
  func aRemovedRowIsReplacedByWhatIsLeftOfItsAction() throws {
    let tabs = [goto("cmd-1", 1), goto("cmd-2", 2), goto("cmd-e", 2)]
    let before = try edits(tabs)
    let second = try row(before, "Go to Tab 2")

    let one = try edits([tabs[0], tabs[2]])
    #expect(one.rowID(replacing: second) == one.rowID(holding: tabs[2]))
    let none = try edits([tabs[0]])
    #expect(none.rowID(replacing: second) == (try row(none, "Go to Tab 2")).id)

    // Only its own keybinding told the list about this one.
    let far = try edits([goto("cmd-9", 12)])
    #expect(try none.rowID(replacing: row(far, "Go to Tab 12")) == nil)
  }

  @Test
  func aResetAsksAboutEveryTakenDefault() throws {
    let standard = [
      entry("cmd-p", "palette.scope.files"),
      leader(["f", "f"], "palette.scope.files"),
    ]
    let holders = [entry("cmd-p", "workspace_tab.create"), leader(["f", "f"], "pane.close")]
    let edits = try edits(holders, defaults: standard)
    let files = try #require(
      edits.sections(filter: .all, search: "").flatMap(\.actions).flatMap(\.rows)
        .first { $0.actionID == "palette.scope.files" })

    let proposal = try #require(edits.reset(files))

    #expect(proposal.removing == holders)
    #expect(proposal.adding == standard)
    #expect(proposal.taken?.text == "⌘p is already New Tab. ⌃. f f is already Close Pane.")
  }

  @Test
  func theLeaderKeyIsNeverGivenToAnAction() throws {
    let standard = entry("ctrl-.", "pane.split_right", in: .pane)
    let tab = entry("cmd-t", "workspace_tab.create")
    let edits = try edits([tab], defaults: [tab, standard])

    let changed = edits.change(try row(edits, "New Tab"), keys: keys("ctrl-."), place: .workspace)
    #expect(changed.refusal == "⌃. is the leader key. Try another.")
    let reset = try #require(edits.reset(try row(edits, "Split Right")))
    #expect(reset.refusal == "⌃. is the leader key. Change the leader key first.")
  }

  @Test
  func theLeaderKeyIsRefusedWhileAKeybindingHoldsIt() throws {
    let edits = try edits([entry("cmd-b", "pane.close", in: .browserPane)])

    #expect(
      edits.leaderClash(Shortcut("cmd-b"))
        == "⌘b is already Close Pane. Change that keybinding first.")
    #expect(edits.leaderClash(Shortcut("cmd-u")) == nil)
  }

  @Test
  func aSequenceThatBeginsALongerOneSaysToPressReturn() throws {
    let split = entry("cmd-e", "pane.split_down")
    let edits = try edits([split, leader(["f", "b"], "workspace_tab.create")])

    let short = edits.change(
      try row(edits, "Split Down"), keys: .leaderSequence(.init(keys: ["f"])),
      place: .workspace)
    #expect(short.taken == nil)
    #expect(
      short.note(returned: [])
        == "Now ⌃. f. Press ↩ after ⌃. f to run Split Down.")

    let long = edits.change(
      try row(edits, "Split Down"), keys: .leaderSequence(.init(keys: ["f", "b"])),
      place: .workspace)
    #expect(long.taken?.text.hasPrefix("⌃. f b is already New Tab.") == true)
  }

  @Test
  func theNoteNamesThePanesWhereTheKeysAreStillOff() throws {
    let off = [KeymapContext.browserPane, .sshPane].map { context in
      KeymapBindingEntry.regular(
        KeymapBinding(context: context, shortcut: Shortcut("cmd-j"), value: .disabled))
    }
    let split = entry("cmd-e", "pane.split_down", in: .pane)
    let edits = try edits(off + [split])
    let row = try row(edits, "Split Down")

    #expect(
      edits.change(row, keys: keys("cmd-j"), place: .pane).note(returned: [])
        == "Now ⌘j in Panes, except in SSH terminals and Browser.")
    #expect(
      edits.change(row, keys: keys("cmd-j"), place: .terminalPane).note(returned: [])
        == "Now ⌘j in Terminals, except in SSH terminals.")
    #expect(
      edits.change(row, keys: keys("cmd-j"), place: .workspace).note(returned: [])
        == "Now ⌘j.")
  }

  @Test
  func aSendKeyChangeMovesOnlyWhatChanged() throws {
    let standing = send("cmd-k", "alt-z")
    let edits = try edits([standing])
    let row = try row(edits, "Send ⌥z")

    let resent = edits.change(row, keys: nil, place: .terminalPane, sending: stroke("escape"))
    #expect(resent.removing == [standing])
    #expect(resent.adding == [send("cmd-k", "escape")])
    #expect(resent.note(returned: []) == "⌘k sends Esc.")

    let rekeyed = edits.change(row, keys: keys("cmd-j"), place: .terminalPane)
    #expect(rekeyed.adding == [send("cmd-j", "alt-z")])
    #expect(rekeyed.note(returned: []) == "⌘j sends ⌥z.")

    let placed = edits.change(row, keys: nil, place: .sshPane)
    #expect(placed.adding == [send("cmd-k", "alt-z", in: .sshPane)])
    #expect(placed.note(returned: []) == "Now works in SSH terminals.")

    #expect(edits.remove(row).removing == [standing])
    #expect(edits.remove(row).note(returned: []) == "⌘k removed.")
    #expect(
      edits.change(row, keys: nil, place: .terminalPane, sending: stroke("option-z")).isEmpty)
  }

  @Test
  func aNewSendKeyIsTakenOnlyWhereItsPlaceOverlaps() throws {
    let standing = send("cmd-k", "alt-z")
    let tab = entry("cmd-t", "workspace_tab.create")
    let edits = try edits([standing, tab])

    let elsewhere = edits.add(
      sending: stroke("escape"), trigger: .shortcut(Shortcut("cmd-k")), place: .sshPane)
    #expect(elsewhere.taken == nil)
    #expect(elsewhere.removing == [])
    #expect(elsewhere.adding == [send("cmd-k", "escape", in: .sshPane)])
    #expect(elsewhere.note(returned: []) == "⌘k sends Esc. Send ⌥z keeps ⌘k elsewhere.")

    let nearest = try self.edits([standing, entry("cmd-k", "pane.close", in: .pane)]).add(
      sending: stroke("escape"), trigger: .shortcut(Shortcut("cmd-k")), place: .sshPane)
    #expect(nearest.note(returned: []) == "⌘k sends Esc. Send ⌥z keeps ⌘k elsewhere.")

    let taken = edits.add(
      sending: stroke("escape"), trigger: .shortcut(Shortcut("cmd-t")), place: .terminalPane)
    #expect(taken.removing == [tab])
    #expect(
      taken.taken?.text == "⌘t is already New Tab. Replacing it leaves that with no keybinding.")
  }

  @Test
  func aQuestionAndANoteNameTheProgram() throws {
    let open = KeymapBindingEntry.regular(
      KeymapBinding(
        context: .workspace, shortcut: Shortcut("cmd-l"),
        value: .action("program.open", payload: ["program": .string("lazygit")])))
    let edits = try edits(
      [open], programs: [TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit")])

    let taken = edits.add(
      sending: stroke("escape"), trigger: .shortcut(Shortcut("cmd-l")), place: .terminalPane)

    #expect(taken.taken?.text.hasPrefix("⌘l is already Open Lazygit.") == true)
    #expect(taken.note(returned: [open]).contains("⌘l is Open Lazygit again."))
  }

  private func stroke(_ key: String) -> InputKeyStroke {
    InputKeyStroke(key)!
  }

  private func send(_ keys: String, _ key: String, in context: KeymapContext = .terminalPane)
    -> KeymapBindingEntry
  {
    .regular(
      KeymapBinding(
        context: context, shortcut: Shortcut(keys),
        value: .action("input.send_key", payload: ["key": .string(key)])))
  }

  @Test
  func aProgramsRowsAreTheOnesThatOpenItAsItIsSetUp() throws {
    func open(_ keys: String, _ payload: [String: ActionPayload]) -> KeymapBindingEntry {
      .regular(
        KeymapBinding(
          context: .workspace, shortcut: Shortcut(keys),
          value: .action("program.open", payload: payload)))
    }
    let programs = ["lazygit", "top"].map { TerminalProgram(id: $0, name: $0, command: $0) }
    let plain = open("cmd-l", ["program": .string("lazygit")])
    let again = open("cmd-e", ["program": .string("lazygit")])
    let placed = open("cmd-u", ["program": .string("lazygit"), "place": .string("tab")])
    let edits = try edits([plain, placed, again], programs: programs)

    #expect(edits.rows(opening: "lazygit").map(\.entry) == [plain, again])
    #expect(edits.rows(opening: "top").map(\.entry) == [nil])
  }

  private func edits(
    _ entries: [KeymapBindingEntry], defaults: [KeymapBindingEntry] = [],
    programs: [TerminalProgram] = []
  ) throws -> KeybindingEdits {
    let registry = try ActionRegistry.builtIns(
      shellActions: .unavailable,
      remoteToolDescriptors: RemoteToolActions.descriptors { _ in })
    let keymap = IbudoKeymap(bindingEntries: entries)
    return KeybindingEdits(
      list: KeybindingList(keymap: keymap, registry: registry, programs: programs), keymap: keymap,
      defaults: IbudoKeymap(bindingEntries: defaults), registry: registry,
      leader: Shortcut("ctrl-."))
  }

  private func bound(_ edits: KeybindingEdits) -> [KeybindingRow] {
    edits.sections(filter: .withKeybinding, search: "").flatMap(\.actions).flatMap(\.rows)
  }

  private func row(_ edits: KeybindingEdits, _ title: String) throws -> KeybindingRow {
    try #require(
      edits.sections(filter: .all, search: "").flatMap(\.actions).flatMap(\.rows)
        .first { $0.title == title }, "\(title)")
  }

  private func keys(_ shortcut: String) -> KeymapBindingTrigger {
    .shortcut(Shortcut(shortcut))
  }

  private func entry(_ keys: String, _ action: String, in context: KeymapContext = .workspace)
    -> KeymapBindingEntry
  {
    .regular(
      KeymapBinding(
        context: context, shortcut: Shortcut(keys),
        value: .action(ActionID(action), payload: [:])))
  }

  private func goto(_ keys: String, _ index: Int) -> KeymapBindingEntry {
    .regular(
      KeymapBinding(
        context: .workspace, shortcut: Shortcut(keys),
        value: .action("workspace_tab.goto", payload: ["index": .number(Double(index))])))
  }

  private func leader(_ keys: [String], _ action: String) -> KeymapBindingEntry {
    .leader(
      LeaderKeymapBinding(
        context: .workspace, sequence: LeaderSequence(keys: keys),
        value: .action(ActionID(action), payload: [:])))
  }
}
