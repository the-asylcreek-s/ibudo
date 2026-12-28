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
    #expect(overlapping.taken?.text.hasPrefix("⌘T is already New Tab.") == true)

    let separate = edits.change(row, keys: keys("cmd-r"), place: .pane)
    #expect(separate.removing == [split])
    #expect(separate.adding == [entry("cmd-r", "pane.split_down", in: .pane)])
    #expect(separate.taken == nil)
    #expect(separate.note(returned: []) == "Split Down is ⌘R, except in Browser.")

    let narrower = edits.change(
      try self.row(edits, "Reload"), keys: keys("cmd-e"), place: .browserPane)
    #expect(narrower.taken == nil)
    #expect(narrower.note(returned: []) == "Reload is ⌘E. Split Down keeps ⌘E elsewhere.")
  }

  @Test
  func aBrokenKeybindingClaimsItsOwnKeys() throws {
    let tab = entry("cmd-t", "workspace_tab.create")
    let close = entry("cmd-t", "pane.close", in: .pane)
    let edits = try edits([tab, close])

    let claim = edits.change(try row(edits, "New Tab"), keys: keys("cmd-t"), place: .workspace)

    #expect(claim.taken?.text.hasPrefix("⌘T is already Close Pane.") == true)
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
    #expect(panes.note(returned: []) == "Reload: Panes.")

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
    #expect(kept.note(returned: []) == "Reload is ⌘R, except in Browser.")
  }

  @Test
  func theNoteNamesAPaneWhereADefaultIsBackOrSwitchedOff() throws {
    let reload = entry("cmd-r", "browser.reload", in: .browserPane)
    let everywhere = entry("cmd-r", "browser.reload")
    let split = entry("cmd-e", "pane.split_down", in: .pane)
    let edits = try edits([everywhere, split], defaults: [reload])

    let taken = edits.change(try row(edits, "Split Down"), keys: keys("cmd-r"), place: .pane)

    #expect(taken.removing == [split, everywhere])
    #expect(taken.note(returned: []) == "Split Down is ⌘R, except in Browser.")

    let override = try self.edits(
      [entry("cmd-r", "pane.split_down", in: .browserPane)], defaults: [reload])
    let moved = override.change(try row(override, "Split Down"), keys: nil, place: .pane)
    #expect(
      moved.note(returned: [reload]) == "Split Down: Panes, except in Browser. ⌘R is Reload again.")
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
    let names = edits.list.results(filter: .withKeybinding, search: "").sections.flatMap(\.rows)
      .map(\.title).filter { $0 != "Split Down" }
    let question = try #require(proposal.taken?.text)
    #expect(names.count == 3)
    #expect(question.hasPrefix("⌘J is already "))
    #expect(question.hasSuffix(" and 1 more."))
  }

  @Test
  func theQuestionSaysWhatReplacingCosts() throws {
    let split = entry("cmd-e", "pane.split_down", in: .pane)
    let onlyOne = try edits([split, entry("cmd-t", "workspace_tab.create")])
    #expect(
      onlyOne.change(try row(onlyOne, "Split Down"), keys: keys("cmd-t"), place: .pane).taken?.text
        == "⌘T is already New Tab. Replacing it leaves that with no keybinding.")

    let another = try edits([
      split, entry("cmd-t", "workspace_tab.create"), entry("cmd-y", "workspace_tab.create"),
    ])
    #expect(
      another.change(try row(another, "Split Down"), keys: keys("cmd-t"), place: .pane).taken?.text
        == "⌘T is already New Tab. Replacing it removes ⌘T everywhere.")
    let everywhere = another.change(
      try row(another, "Split Down"), keys: keys("cmd-t"), place: .workspace)
    #expect(everywhere.taken?.text == "⌘T is already New Tab.")
    #expect(everywhere.taken?.emphasized == ["⌘T", "New Tab"])
  }

  @Test
  func aChangeSendsEntriesBackAsTheyStand() throws {
    let split = entry("cmd-e", "pane.split_down", in: .workspaceTab)
    let edits = try edits([split])
    let row = try row(edits, "Split Down")

    let moved = edits.change(row, keys: keys("cmd-j"), place: .workspace)
    #expect(moved.removing == [split])
    #expect(moved.adding == [entry("cmd-j", "pane.split_down", in: .workspaceTab)])
    #expect(moved.note(returned: []) == "Split Down is ⌘J.")

    let placed = edits.change(row, keys: nil, place: .pane)
    #expect(placed.adding == [entry("cmd-e", "pane.split_down", in: .pane)])
    #expect(placed.note(returned: []) == "Split Down: Panes.")

    let another = edits.add(row, keys: keys("cmd-j"), place: .pane)
    #expect(another.removing.isEmpty)
    #expect(another.adding == [entry("cmd-j", "pane.split_down", in: .pane)])

    let removed = edits.remove(row)
    #expect(removed.removing == [split])
    #expect(removed.adding.isEmpty)
    #expect(removed.note(returned: []) == "Split Down removed.")
    #expect(
      removed.note(returned: [entry("cmd-e", "workspace_tab.create")]) == "⌘E is New Tab again.")

    #expect(edits.change(row, keys: keys("cmd-e"), place: .workspace).isEmpty)
    #expect(edits.add(row, keys: keys("cmd-e"), place: .workspace).isEmpty)
  }

  @Test
  func anAddedDefaultIsTheDefaultsOwnEntry() throws {
    let standing = entry("cmd-d", "pane.split_right", in: .workspaceTab)
    let edits = try edits([], defaults: [standing])
    let unbound = try row(edits, "Split Right", .allActions)

    let proposal = edits.add(unbound, keys: keys("cmd-d"), place: .workspace)

    #expect(proposal.adding == [standing])
  }

  @Test
  func aNumberedRowMovesOnlyTheNumbersItHas() throws {
    let full = (1...9).map { goto("cmd-\($0)", $0) }
    let partial = (2...9).map { goto("cmd-\($0)", $0) }
    let shortcuts = Dictionary(uniqueKeysWithValues: (1...9).map { ($0, Shortcut("ctrl-\($0)")) })

    for (entries, title) in [(full, "Go to Tab 1–9"), (partial, "Go to Tab 2–9")] {
      let edits = try edits(entries)
      let first = 10 - entries.count
      let proposal = edits.change(
        try row(edits, title), keys: .numbered(shortcuts.filter { $0.key >= first }),
        place: .workspace)
      #expect(proposal.removing == entries)
      #expect(proposal.adding.map(\.value) == entries.map(\.value))
      #expect(proposal.adding.first?.trigger == .shortcut(Shortcut("ctrl-\(first)")))
      #expect(proposal.note(returned: []) == "\(title) is ⌃\(first)–9.")
    }

    let empty = try edits([])
    let added = empty.add(
      try row(empty, "Go to Tab 1–9", .allActions), keys: .numbered(shortcuts), place: .workspace)
    #expect(added.adding == (1...9).map { goto("ctrl-\($0)", $0) })
  }

  @Test
  func aNumberedRowNamesTheTakenKeys() throws {
    let numbers = (1...9).map { goto("cmd-\($0)", $0) }
    let shortcuts = Dictionary(uniqueKeysWithValues: (1...9).map { ($0, Shortcut("ctrl-\($0)")) })
    for (held, keys) in [([3], "⌃3"), ([2, 5], "⌃2–5")] {
      let edits = try edits(
        numbers + held.map { entry("ctrl-\($0)", "workspace_tab.create") })

      let proposal = edits.change(
        try row(edits, "Go to Tab 1–9"), keys: .numbered(shortcuts), place: .workspace)

      #expect(proposal.taken?.text.hasPrefix("\(keys) is already New Tab") == true)
    }
  }

  @Test
  func aMovedDefaultResetsToItsKeys() throws {
    let moved = entry("cmd-j", "pane.split_right", in: .pane)
    let standard = entry("cmd-d", "pane.split_right", in: .pane)
    let edits = try edits([moved], defaults: [standard])
    let row = try row(edits, "Split Right")

    let reset = try #require(edits.resets()[row.id])
    #expect(reset.label == "Reset to ⌘D")
    #expect(reset.accessibilityLabel == "Reset Split Right to Command D")
    let proposal = try #require(edits.reset(row))
    #expect(proposal.removing == [moved])
    #expect(proposal.adding == [standard])
    #expect(proposal.note(returned: []) == "Split Right is back to ⌘D.")

    let off = KeymapBindingEntry.regular(
      KeymapBinding(context: .browserPane, shortcut: Shortcut("cmd-d"), value: .disabled))
    let partly = try self.edits([moved, off], defaults: [standard])
    #expect(
      partly.reset(row)?.note(returned: []) == "Split Right is back to ⌘D, except in Browser.")
  }

  @Test
  func aPlaceAloneResetsToDefault() throws {
    let standard = entry("cmd-d", "pane.split_right", in: .pane)
    let edits = try edits([entry("cmd-d", "pane.split_right")], defaults: [standard])
    let row = try row(edits, "Split Right")

    #expect(edits.resets()[row.id]?.label == "Reset to Default")
    #expect(edits.reset(row)?.note(returned: []) == "Split Right is back to its default.")
  }

  @Test
  func aLostDefaultIsNamedOnTheRowThatIsLeft() throws {
    let standard = [
      entry("cmd-p", "palette.scope.files"),
      leader(["f", "f"], "palette.scope.files"),
    ]
    let oneLeft = try edits([standard[1]], defaults: standard)
    let left = try #require(
      oneLeft.list.results(filter: .withKeybinding, search: "").sections
        .first?.rows.first)
    #expect(oneLeft.resets() == [left.id: try #require(oneLeft.resets()[left.id])])
    #expect(oneLeft.resets()[left.id]?.label == "Reset to ⌘P")
    #expect(oneLeft.reset(left)?.removing == [])
    #expect(oneLeft.reset(left)?.adding == [standard[0]])

    let noneLeft = try edits([], defaults: standard)
    let unbound = try row(noneLeft, left.title, .allActions)
    #expect(noneLeft.resets()[unbound.id]?.label == "Reset to ⌘P and ⌃. f f")

    let three = try edits([], defaults: standard + [entry("cmd-u", "palette.scope.files")])
    #expect(three.resets()[unbound.id]?.label == "Reset to Default")
  }

  @Test
  func anExtraKeybindingResetsByLeaving() throws {
    let standard = entry("cmd-d", "pane.split_right", in: .pane)
    let extra = entry("cmd-j", "pane.split_right", in: .pane)
    let edits = try edits([standard, extra], defaults: [standard])
    let rows = edits.list.results(filter: .withKeybinding, search: "").sections.flatMap(\.rows)

    #expect(edits.resets().keys.sorted() == [rows[1].id])
    #expect(edits.resets()[rows[1].id]?.label == "Reset to Default")
    #expect(edits.reset(rows[0])?.removing == [extra])
    #expect(edits.reset(rows[0])?.adding == [])
  }

  @Test
  func theLastTabAndTheNumberedTabsResetApart() throws {
    let numbers = (1...9).map { goto("cmd-\($0)", $0) }
    let last = goto("cmd-0", 0)
    let movedLast = goto("cmd-j", 0)
    let shifted = (1...9).map { goto("ctrl-\($0)", $0) }

    let lastMoved = try edits(numbers + [movedLast], defaults: numbers + [last])
    let lastRow = try row(lastMoved, "Go to Last Tab")
    #expect(Array(lastMoved.resets().keys) == [lastRow.id])
    #expect(lastMoved.reset(lastRow)?.adding == [last])

    let numbersMoved = try edits(shifted + [last], defaults: numbers + [last])
    let numberRow = try row(numbersMoved, "Go to Tab 1–9")
    #expect(Array(numbersMoved.resets().keys) == [numberRow.id])
    #expect(numbersMoved.resets()[numberRow.id]?.label == "Reset to ⌘1–9")
    #expect(numbersMoved.reset(numberRow)?.removing == shifted)
    #expect(numbersMoved.reset(numberRow)?.adding == numbers)

    let lastRemoved = try edits(numbers, defaults: numbers + [last])
    let emptyRow = try row(lastRemoved, "Go to Last Tab", .allActions)
    #expect(lastRemoved.resets().mapValues(\.label) == [emptyRow.id: "Reset to ⌘0"])
    #expect(lastRemoved.reset(emptyRow)?.adding == [last])
    #expect(lastRemoved.add(emptyRow, keys: keys("cmd-j"), place: .workspace).adding == [movedLast])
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
      edits.list.results(filter: .allActions, search: "").sections.flatMap(\.rows)
        .first { $0.actionID == "palette.scope.files" })

    let proposal = try #require(edits.reset(files))

    #expect(proposal.removing == holders)
    #expect(proposal.adding == standard)
    #expect(proposal.taken?.text == "⌘P is already New Tab. ⌃. f f is already Close Pane.")
  }

  @Test
  func theLeaderKeyIsNeverGivenToAnAction() throws {
    let standard = entry("ctrl-.", "pane.split_right", in: .pane)
    let numbers = (1...9).map { goto("cmd-\($0)", $0) }
    let edits = try edits(numbers, defaults: numbers + [standard])
    var shortcuts = Dictionary(uniqueKeysWithValues: (1...9).map { ($0, Shortcut("ctrl-\($0)")) })
    shortcuts[3] = Shortcut("ctrl-.")

    let numbered = edits.change(
      try row(edits, "Go to Tab 1–9"), keys: .numbered(shortcuts), place: .workspace)
    #expect(numbered.refusal == "⌃. is the leader key. Try another.")
    let reset = try #require(edits.reset(try row(edits, "Split Right", .allActions)))
    #expect(reset.refusal == "⌃. is the leader key. Change the leader key first.")
  }

  @Test
  func theLeaderKeyIsRefusedWhileAKeybindingHoldsIt() throws {
    let edits = try edits([entry("cmd-b", "pane.close", in: .browserPane)])

    #expect(
      edits.leaderClash(Shortcut("cmd-b"))
        == "⌘B is already Close Pane. Change that keybinding first.")
    #expect(edits.leaderClash(Shortcut("cmd-u")) == nil)
  }

  @Test
  func aSequenceThatBeginsALongerOneSaysToPressReturn() throws {
    let split = entry("cmd-e", "pane.split_down")
    let edits = try edits([split, leader(["f", "b"], "workspace_tab.create")])

    let short = edits.change(
      try row(edits, "Split Down"), keys: .one(.leaderSequence(.init(keys: ["f"]))),
      place: .workspace)
    #expect(short.taken == nil)
    #expect(
      short.note(returned: [])
        == "Split Down is ⌃. f. Press ↩ after ⌃. f to run Split Down.")

    let long = edits.change(
      try row(edits, "Split Down"), keys: .one(.leaderSequence(.init(keys: ["f", "b"]))),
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
        == "Split Down is ⌘J, except in SSH terminals and Browser.")
    #expect(
      edits.change(row, keys: keys("cmd-j"), place: .terminalPane).note(returned: [])
        == "Split Down is ⌘J, except in SSH terminals.")
    #expect(
      edits.change(row, keys: keys("cmd-j"), place: .workspace).note(returned: [])
        == "Split Down is ⌘J.")
  }

  @Test
  func aSendKeyChangeMovesOnlyWhatChanged() throws {
    let standing = send("cmd-k", "alt-z")
    let edits = try edits([standing])
    let row = try row(edits, "Send ⌥Z")

    let resent = edits.change(row, keys: nil, place: .terminalPane, sending: stroke("escape"))
    #expect(resent.removing == [standing])
    #expect(resent.adding == [send("cmd-k", "escape")])
    #expect(resent.note(returned: []) == "⌘K sends Esc.")

    let rekeyed = edits.change(row, keys: keys("cmd-j"), place: .terminalPane)
    #expect(rekeyed.adding == [send("cmd-j", "alt-z")])
    #expect(rekeyed.note(returned: []) == "⌘J sends ⌥Z.")

    let placed = edits.change(row, keys: nil, place: .sshPane)
    #expect(placed.adding == [send("cmd-k", "alt-z", in: .sshPane)])
    #expect(placed.note(returned: []) == "Send ⌥Z: SSH terminals.")

    #expect(edits.remove(row).removing == [standing])
    #expect(edits.remove(row).note(returned: []) == "Send ⌥Z removed.")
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
    #expect(elsewhere.note(returned: []) == "⌘K sends Esc. Send ⌥Z keeps ⌘K elsewhere.")

    let nearest = try self.edits([standing, entry("cmd-k", "pane.close", in: .pane)]).add(
      sending: stroke("escape"), trigger: .shortcut(Shortcut("cmd-k")), place: .sshPane)
    #expect(nearest.note(returned: []) == "⌘K sends Esc. Send ⌥Z keeps ⌘K elsewhere.")

    let taken = edits.add(
      sending: stroke("escape"), trigger: .shortcut(Shortcut("cmd-t")), place: .terminalPane)
    #expect(taken.removing == [tab])
    #expect(
      taken.taken?.text == "⌘T is already New Tab. Replacing it leaves that with no keybinding.")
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

  private func edits(
    _ entries: [KeymapBindingEntry], defaults: [KeymapBindingEntry] = []
  ) throws -> KeybindingEdits {
    let registry = try ActionRegistry.builtIns(
      shellActions: .unavailable,
      remoteToolDescriptors: RemoteToolActions.descriptors { _ in })
    let keymap = IbudoKeymap(bindingEntries: entries)
    return KeybindingEdits(
      list: KeybindingList(keymap: keymap, registry: registry), keymap: keymap,
      defaults: IbudoKeymap(bindingEntries: defaults), registry: registry,
      leader: Shortcut("ctrl-."))
  }

  private func row(
    _ edits: KeybindingEdits, _ title: String, _ filter: KeybindingFilter = .withKeybinding
  ) throws -> KeybindingRow {
    try #require(
      edits.list.results(filter: filter, search: "").sections.flatMap(\.rows)
        .first { $0.title == title }, "\(title)")
  }

  private func keys(_ shortcut: String) -> KeybindingKeys {
    .one(.shortcut(Shortcut(shortcut)))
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
