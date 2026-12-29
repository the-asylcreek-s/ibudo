import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

/// Changing keybindings in the real Settings window, with keys sent to it.
@MainActor
final class KeybindingsEditingTests: KeybindingsEditingTestCase {
  private static let splitDown = "pane.split_down|Pane|cmd-shift-d"
  private static let newTab = "workspace_tab.create|Workspace|cmd-t"
  private static let firstRow = "command_palette.open|Workspace|cmd-k"
  private static let search = "settings.keybindings.search"
  private static let lazygit = TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit")

  func testRecordedKeysRunAtOnceAndUndoByButtonAndEditUndo() async throws {
    try await open(search: "split down")
    let before = try keymapText()

    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    try await waitUntil { self.action("cmd-e", in: .pane) == "pane.split_down" }
    XCTAssertNil(action("cmd-shift-d", in: .pane))
    try await waitUntil { self.note == "Now ⌘e in Panes." }
    XCTAssertNil(editor.open)

    try await press("keybinding.note.undo")
    try await waitUntil { self.note == nil }
    XCTAssertEqual(try keymapText(), before)
    XCTAssertEqual(action("cmd-shift-d", in: .pane), "pane.split_down")

    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    try await waitUntil { self.note != nil }
    // What Edit > Undo sends. An unhosted test has no key window for the menu to send it to.
    XCTAssertEqual(window.undoManager?.canUndo, true)
    XCTAssertTrue(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)
    try await waitUntil { self.note == nil }
    XCTAssertEqual(try keymapText(), before)
  }

  func testCommandWAndCommandTAreRecordedRatherThanRun() async throws {
    try await open(search: "split down")
    let target = MenuTarget()
    let restoreMenu = installMenu(newTab: target)
    defer { restoreMenu() }
    try await press("keybinding.keys.\(Self.splitDown)")

    send("w", 13, .command)
    try await waitUntil { self.message?.hasPrefix("⌘w is already Close Pane.") == true }
    XCTAssertTrue(window.isVisible)
    send("\u{1B}", 53)
    XCTAssertNil(editor.open)

    try await press("keybinding.keys.\(Self.splitDown)")
    send("t", 17, .command)
    try await waitUntil { self.message?.hasPrefix("⌘t is already New Tab.") == true }
    XCTAssertEqual(target.count, 0)

    send("\r", 36)
    try await waitUntil { self.note == "Now ⌘t in Panes." }
    send("t", 17, .command, isRepeat: true)
    XCTAssertEqual(target.count, 0, "⌘t is still held after it was recorded")
    send("t", 17, .command)
    XCTAssertEqual(target.count, 1, "The menu runs ⌘t once nothing is recording")
  }

  func testReplaceTakesTheKeysByButtonAndByReturn() async throws {
    try await open(search: "split down")
    let before = try keymapText()

    for byReturn in [false, true] {
      try await press("keybinding.keys.\(Self.splitDown)")
      send("t", 17, .command)
      try await waitUntil { self.element("keybinding.strip.replace") != nil }
      XCTAssertEqual(try keymapText(), before, "Nothing is saved while it asks")
      if byReturn {
        send("\r", 36)
      } else {
        try await press("keybinding.strip.replace")
      }
      try await waitUntil { self.action("cmd-t", in: .pane) == "pane.split_down" }
      try await waitUntil { self.note == "Now ⌘t in Panes." }
      XCTAssertNil(action("cmd-t", in: .workspace))
      try await press("keybinding.note.undo")
      try await waitUntil { self.note == nil }
    }
  }

  func testTheNoteGoesByItselfAndCommandZStillUndoes() async throws {
    try await open(search: "split down")
    editor.noteDuration = .milliseconds(30)
    let before = try keymapText()

    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    try await waitUntil { self.editor.note?.text == "Now ⌘e in Panes." }
    try await waitUntil { self.editor.note == nil }
    XCTAssertEqual(action("cmd-e", in: .pane), "pane.split_down")

    XCTAssertTrue(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)
    try await waitUntil { self.action("cmd-shift-d", in: .pane) == "pane.split_down" }
    XCTAssertEqual(try keymapText(), before)
  }

  func testAChangedRowStaysWhileItSaysSo() async throws {
    try await open(search: "cmd shift d")
    model.keybindingFilter = .withKeybinding

    try await press("keybinding.keys.\(Self.splitDown)")
    try await press("keybinding.strip.remove")

    try await waitUntil { self.note == "⇧⌘d removed." }
    XCTAssertNotNil(element("keybinding.pane.split_down"), "It has no keys to be found by now")
    try await press("keybinding.note.undo")
    try await waitUntil { self.element("keybinding.\(Self.splitDown)") != nil }
    XCTAssertNil(note)
  }

  func testAnOpenRowStaysOnceItsNoteHasGone() async throws {
    try await open(search: "cmd shift d")
    editor.noteDuration = .milliseconds(30)
    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    let changed = "pane.split_down|Pane|cmd-e"
    try await waitUntil { self.editor.note?.rowID == changed }

    for another in [false, true] {
      editor.record(changed)
      if another { editor.addAnother(changed, in: .pane) }
      try await waitUntil { self.editor.note == nil }
      try await waitUntil { self.element("keybinding.\(another ? "draft|" : "")\(changed)") != nil }
      editor.cancel()
    }
    try await waitUntil { self.element("keybinding.\(changed)") == nil }
  }

  func testARemovedRowThatLeavesNothingSaysSoAboveTheList() async throws {
    try await open(
      search: "tab 12",
      keymap:
        #"[{"context": "Workspace", "bindings": {"cmd-e": ["workspace_tab.goto", {"index": 12}]}}]"#
    )
    let row = "workspace_tab.goto|Workspace|cmd-e"
    try await press("keybinding.keys.\(row)")
    try await press("keybinding.strip.remove")

    try await waitUntil { self.note == "⌘e removed." }
    XCTAssertNil(element("keybinding.\(row)"))
    try await press("keybinding.note.undo")
    try await waitUntil { self.element("keybinding.\(row)") != nil }
  }

  func testAnUndoThatFailsSaysSoWithoutItsRow() async throws {
    try await open(search: "split down")
    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    try await waitUntil { self.note == "Now ⌘e in Panes." }

    try writeKeymap("[]")
    _ = await owner.reloadFiles()
    editor.undo()

    try await waitUntil { self.editor.note?.canUndo == false }
    try await waitUntil { self.note != nil && self.note == self.editor.note?.text }
  }

  func testOneNumberChangesAndResetsAlone() async throws {
    try await open(search: "go to tab 3")
    let row = "workspace_tab.goto|Workspace|cmd-3"

    try await press("keybinding.keys.\(row)")
    send("3", 20, .option)
    try await waitUntil { self.note == "Now ⌥3." }
    XCTAssertEqual(action("cmd-2", in: .workspace), "workspace_tab.goto")
    XCTAssertEqual(
      routing.shortcutMap.binding(for: Shortcut("option-3"), in: .workspace)?.payload["index"],
      .number(3))

    try await press("keybinding.reset.workspace_tab.goto|Workspace|option-3")
    try await waitUntil { self.note == "Back to the default." }
    XCTAssertEqual(action("cmd-3", in: .workspace), "workspace_tab.goto")
    XCTAssertNil(action("option-3", in: .workspace))
  }

  func testAddAnotherRemoveResetAndPlace() async throws {
    try await open(search: "split down")

    editor.addAnother(Self.splitDown, in: .pane)
    send("e", 14, .command)
    try await waitUntil { self.action("cmd-e", in: .pane) == "pane.split_down" }
    XCTAssertEqual(action("cmd-shift-d", in: .pane), "pane.split_down")

    let added = "pane.split_down|Pane|cmd-e"
    try await press("keybinding.keys.\(added)")
    try await press("keybinding.strip.remove")
    try await waitUntil { self.note == "⌘e removed." }
    XCTAssertNil(action("cmd-e", in: .pane))

    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    try await waitUntil { self.element("keybinding.reset.\(added)") != nil }
    try await press("keybinding.reset.\(added)")
    try await waitUntil { self.note == "Back to the default." }
    XCTAssertEqual(action("cmd-shift-d", in: .pane), "pane.split_down")

    editor.setPlace(.browserPane, id: Self.splitDown)
    try await waitUntil { self.note == "Now works in Browser." }
    XCTAssertEqual(action("cmd-shift-d", in: .browserPane), "pane.split_down")
    editor.setPlace(.pane, id: "browser.reload|BrowserPane|cmd-r")
    try await waitUntil { self.note == "Now works in Panes." }
    XCTAssertEqual(action("cmd-r", in: .browserPane), "browser.reload")
    XCTAssertEqual(action("cmd-r", in: .pane), "browser.reload")
  }

  func testAnotherKeybindingIsAddedUnderTheOnesThereAre() async throws {
    try await open(
      search: "back",
      keymap: """
        [{"context": "BrowserPane",
          "bindings": {"cmd-e": "browser.back", "cmd-j": "browser.back"}}]
        """)
    let first = try XCTUnwrap(
      editor.edits?.sections(filter: .withKeybinding, search: "back")
        .flatMap(\.actions).first { $0.rows[0].actionID == "browser.back" })
    XCTAssertNil(element("keybinding.place.\(first.rows[0].id)"))
    // A browser action works in one place, so it asks for the keys at once.
    try await press("keybinding.add.\(first.id)")
    try await waitUntil { self.element("keybinding.draft|\(first.id)") != nil }

    let names = first.rows.map { "keybinding.\($0.id)" } + ["keybinding.draft|\(first.id)"]
    XCTAssertGreaterThan(names.count, 2)
    let found = accessibilityTree(try XCTUnwrap(window.contentView))
      .compactMap { $0.accessibilityIdentifier?() }.filter(names.contains)
    XCTAssertEqual(found, names)

    send("u", 32, .command)
    try await waitUntil { self.note == "Now ⌘u in Browser." }
    XCTAssertEqual(action("cmd-u", in: .browserPane), "browser.back")
    XCTAssertEqual(action("cmd-e", in: .browserPane), "browser.back")
  }

  func testUndoAfterSearchingUndoesTheChangeAndNotTheSearch() async throws {
    try await open(search: "")
    let before = try keymapText()
    let search = try XCTUnwrap(
      textField(placeholder: "Search by action, place or keys", in: window.contentView))
    XCTAssertTrue(window.makeFirstResponder(search))
    (window.firstResponder as? NSTextView)?.insertText(
      "split down", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await waitUntil { self.model.keybindingSearch == "split down" }

    editor.setPlace(.browserPane, id: Self.splitDown)
    try await waitUntil { self.note == "Now works in Browser." }
    XCTAssertTrue(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)

    try await waitUntil { self.note == nil }
    XCTAssertEqual(try keymapText(), before)
    XCTAssertEqual(model.keybindingSearch, "split down")
  }

  func testTheSearchComesAfterTheSettingsAndStaysWithTheList() async throws {
    try await open(search: "")
    let leader = try XCTUnwrap(frame("keymap.leader"))
    let below = try XCTUnwrap(frame(Self.search))
    XCTAssertGreaterThan(leader.minY, below.maxY)
    XCTAssertGreaterThan(below.minY, try XCTUnwrap(frame("keybinding.\(Self.firstRow)")).maxY)

    let scrollView = try XCTUnwrap(listScrollView(in: try XCTUnwrap(window.contentView)))
    try await scroll(scrollView, to: 2500)
    let top = try XCTUnwrap(frame(Self.search)).minY
    XCTAssertGreaterThan(top, below.maxY)
    try await scroll(scrollView, to: 3000)
    XCTAssertEqual(try XCTUnwrap(frame(Self.search)).minY, top)

    let field = try XCTUnwrap(
      textField(placeholder: "Search by action, place or keys", in: window.contentView))
    XCTAssertTrue(window.makeFirstResponder(field))
    // The list gets much shorter while typing, and the settings stay above it.
    for letter in "new tab" {
      let text = try XCTUnwrap(window.firstResponder as? NSTextView)
      text.insertText(String(letter), replacementRange: text.selectedRange())
      try await Task.sleep(for: .milliseconds(5))
    }
    try await waitUntil { self.element("keybinding.\(Self.newTab)") != nil }
    XCTAssertEqual(model.keybindingSearch, "new tab")
    XCTAssertEqual(try XCTUnwrap(frame(Self.search)).minY, top)
    XCTAssertNotNil(element("keymap.leader"))
  }

  func testClickingTheSearchBringsTheListUp() async throws {
    try await open(search: "")
    let below = try XCTUnwrap(frame(Self.search))
    let field = try XCTUnwrap(
      textField(placeholder: "Search by action, place or keys", in: window.contentView))

    XCTAssertTrue(window.makeFirstResponder(field))

    let visible = window.convertToScreen(window.contentLayoutRect)
    try await waitUntil {
      self.frame(Self.search).map { visible.maxY - $0.maxY < 30 && $0.minY > below.maxY } == true
    }
  }

  func testARefusalStaysWhileTheKeysAreLetGo() async throws {
    try await open(search: "split down")
    try await press("keybinding.keys.\(Self.splitDown)")

    send("q", 12, .command)
    let refusal = try XCTUnwrap(message)
    for held in [NSEvent.ModifierFlags.command, []] {
      send("", 55, held, type: .flagsChanged)
      XCTAssertEqual(message, refusal)
    }
  }

  func testAPlacePickedWhileAResetAsksSavesNothing() async throws {
    try await open(
      search: "split down",
      keymap: """
        [{"context": "Pane", "bindings": {"cmd-shift-d": null, "cmd-e": "pane.split_down"}},
         {"context": "Workspace", "bindings": {"cmd-shift-d": "workspace_tab.create"}}]
        """)
    let before = try keymapText()
    let row = "pane.split_down|Pane|cmd-e"
    try await waitUntil { self.element("keybinding.keys.\(row)") != nil }

    editor.reset(row)
    XCTAssertEqual(message?.hasPrefix("⇧⌘d is already New Tab."), true)
    editor.setPlace(.browserPane, id: row)

    XCTAssertEqual(editor.open?.place, .browserPane)
    guard case .record = editor.open?.step else { return XCTFail("The row should ask for keys") }
    XCTAssertEqual(try keymapText(), before)
  }

  func testAnActionWithoutAKeybindingIsAdded() async throws {
    try await open(search: "new workspace")
    let found = editor.edits?.sections(filter: .all, search: "new workspace")
    let row = try XCTUnwrap(found?.first?.actions.first?.rows.first)
    XCTAssertNil(row.entry)

    try await press("keybinding.keys.\(row.id)")
    send("u", 32, [.command, .option])
    try await waitUntil { self.note == "Now ⌥⌘u." }
    XCTAssertEqual(action("cmd-option-u", in: .workspace), row.actionID)
  }

  func testEscapeLosingFocusAndLeavingThePageCloseTheRowWithoutSaving() async throws {
    try await open(search: "split down")
    let before = try keymapText()
    let closes: [() -> Void] = [
      { self.send("\u{1B}", 53) },
      {
        NotificationCenter.default.post(
          name: NSWindow.didResignKeyNotification, object: self.window)
      },
      { self.model.select("Terminal") },
    ]
    for close in closes {
      model.select("Keybindings")
      model.keybindingSearch = "split down"
      try await press("keybinding.keys.\(Self.splitDown)")
      XCTAssertNotNil(editor.open)
      close()
      XCTAssertNil(editor.open)
      send("e", 14, .command)
      XCTAssertFalse(editor.isMonitoringKeys)
      XCTAssertEqual(try keymapText(), before)
    }

    send("w", 13, .command)
    XCTAssertFalse(window.isVisible)
  }

  func testClosingTheWindowWhileASaveRunsLeavesNothingBehind() async throws {
    try await open(search: "split down")
    try await press("keybinding.keys.\(Self.splitDown)")
    XCTAssertTrue(editor.isMonitoringKeys)

    send("e", 14, .command)
    window.close()
    try await waitUntil { self.action("cmd-e", in: .pane) == "pane.split_down" }
    try await waitUntil { self.editor.edits?.row("pane.split_down|Pane|cmd-e") != nil }

    XCTAssertNil(editor.open)
    XCTAssertFalse(editor.isMonitoringKeys)
    XCTAssertNil(editor.note)
    XCTAssertFalse(window.isVisible)
  }

  func testAnOutsideEditABrokenFileAndAFailedSave() async throws {
    try await open(search: "split down")

    try await press("keybinding.keys.\(Self.splitDown)")
    try writeKeymap(
      #"[{"context": "Pane", "bindings": {"cmd-shift-d": null, "cmd-j": "pane.split_down"}}]"#)
    _ = await owner.reloadFiles()
    try await waitUntil { self.editor.open == nil }

    let moved = "pane.split_down|Pane|cmd-j"
    try await press("keybinding.keys.\(moved)")
    let folder = owner.current.paths.keymapURL.deletingLastPathComponent().path
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
    }
    send("e", 14, .command)
    try await waitUntil { self.editor.open?.message != nil }
    XCTAssertEqual(editor.openID, moved)
    XCTAssertNil(owner.operationError, "The row says it, so Needs attention does not")
    XCTAssertNil(editor.note)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
    try writeKeymap("not JSON")
    _ = await owner.reloadFiles()
    try await waitUntil { self.editor.open == nil }
    try await waitUntil { self.isEnabled("keybinding.keys.\(moved)") == false }
    XCTAssertEqual(isEnabled("keybinding.place.\(moved)"), false)
    XCTAssertEqual(isEnabled("keymap.leader"), true)
  }

  func testTheLeaderKeyIsRecordedRefusedAndUndone() async throws {
    // Fewer rows to read through for each check.
    try await open(
      search: "", filter: .changed,
      keymap: #"[{"context": "Workspace", "bindings": {"ctrl-b": "pane.split_down"}}]"#)
    let before = owner.current.config.keymap.leader
    let config = owner.current.paths.configURL
    let written = try String(contentsOf: config, encoding: .utf8)
    XCTAssertTrue(written.contains("leader = "))

    try await press("keymap.leader")
    send("b", 11, .control)
    try await waitUntil {
      self.editor.open?.message
        == "⌃b is already Split Down. Change that keybinding first."
    }
    XCTAssertEqual(owner.current.config.keymap.leader, before)

    send("y", 16, .control)
    try await waitUntil { self.note == "Now ⌃y." }
    XCTAssertEqual(owner.current.config.keymap.leader, Shortcut("ctrl-y"))
    XCTAssertTrue(owner.isChanged(.leader))

    try await press("keybinding.note.undo")
    try await waitUntil { self.note == nil }
    XCTAssertEqual(owner.current.config.keymap.leader, before)
    XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), written)

    try FileManager.default.removeItem(at: config)
    try await press("keymap.leader")
    send("y", 16, .control)
    try await waitUntil { self.editor.open?.message != nil }
    XCTAssertEqual(editor.open?.message?.hasPrefix("The source file is missing."), true)
  }

  func testAnActionsFirstLineOpenedOffScreenComesIntoView() async throws {
    try await assertComesIntoView { $0.record(Self.newTab) }
  }

  func testAnActionsSecondLineOpenedOffScreenComesIntoView() async throws {
    try await assertComesIntoView { $0.record("workspace_tab.create|Workspace|cmd-e") }
  }

  func testALineAddedOffScreenComesIntoView() async throws {
    try await assertComesIntoView { $0.addAnother(Self.newTab, in: .pane) }
  }

  func testKeysSetInAProgramsFormAreSavedUndoneAndRemoved() async throws {
    try await openProgramForm(Self.lazygit)
    let before = try keymapText()

    try await recordFromForm()
    send("e", 14, .command)
    try await waitUntil { self.action("cmd-e", in: .workspace) == "program.open" }
    try await waitUntil { self.note == "Now ⌘e." }
    XCTAssertNil(editor.open)

    try await press("keybinding.note.undo")
    try await waitUntil { self.note == nil }
    XCTAssertEqual(try keymapText(), before)

    try await recordFromForm()
    send("e", 14, .command)
    try await press("programs.keys.program.open|Workspace|cmd-e")
    try await press("keybinding.strip.remove")
    try await waitUntil { self.note == "⌘e removed." }
    XCTAssertNil(action("cmd-e", in: .workspace))
    XCTAssertEqual(owner.current.config.terminal.programs, [Self.lazygit])

    // Nothing is left for ⌘Z to bring back once the program is gone.
    await model.removeProgram().value
    XCTAssertEqual(owner.current.config.terminal.programs, [])
    XCTAssertEqual(window.undoManager?.canUndo, false)
  }

  func testAProgramsFormAsksBeforeItTakesKeys() async throws {
    try await openProgramForm(Self.lazygit)
    let before = try keymapText()

    try await recordFromForm()
    send("t", 17, .command)
    try await waitUntil { self.message?.hasPrefix("⌘t is already New Tab.") == true }
    XCTAssertEqual(try keymapText(), before)

    try await press("keybinding.strip.replace")
    try await waitUntil { self.action("cmd-t", in: .workspace) == "program.open" }
  }

  func testANewProgramIsSavedBeforeItsKeysAreRecorded() async throws {
    try await openProgramForm(nil)
    let draft = try XCTUnwrap(model.programDraft)
    try await waitUntil { self.isEnabled("programs.keys") == false }

    draft.edit { $0.name = "Lazygit" }
    draft.edit { $0.command = "lazygit" }
    try await waitUntil { self.isEnabled("programs.keys") == true }
    try await recordFromForm()
    XCTAssertEqual(owner.current.config.terminal.programs, [Self.lazygit])

    send("e", 14, .command)
    try await waitUntil { self.action("cmd-e", in: .workspace) == "program.open" }
    try await waitUntil { self.element("programs.keys.program.open|Workspace|cmd-e") != nil }
    XCTAssertTrue(model.programDraft === draft)
  }

  func testLeavingThePageWhileAProgramIsSavedStartsNoRecording() async throws {
    try await openProgramForm(nil)
    let draft = try XCTUnwrap(model.programDraft)
    draft.edit { $0.name = "Lazygit" }
    draft.edit { $0.command = "lazygit" }
    try await waitUntil { self.isEnabled("programs.keys") == true }

    try await press("programs.keys")
    model.select("Terminal")
    // The button's own save starts once this one is under way, so the second wait covers it.
    for _ in 1...2 { _ = await draft.commit().value }
    XCTAssertEqual(owner.current.config.terminal.programs, [Self.lazygit])
    XCTAssertNil(editor.open)
  }

  func testEscapeAndClosingAProgramsFormStopTheRecording() async throws {
    try await openProgramForm(Self.lazygit)
    let before = try keymapText()

    try await recordFromForm()
    send("\u{1B}", 53)
    XCTAssertNil(editor.open)
    XCTAssertNotNil(model.programDraft)

    try await recordFromForm()
    try await press("programs.done")
    try await waitUntil { self.model.programDraft == nil }
    XCTAssertNil(editor.open)
    XCTAssertEqual(try keymapText(), before)
  }

  /// SwiftUI can redraw a row while `openID` is being set, so it has to hear about the change again.
  func testAViewRedrawnWhileARowOpensOrClosesHearsAboutItAgain() async throws {
    try await open(search: "split down")
    let view = RedrawnWhileSet(editor)
    view.draw()

    editor.record(Self.splitDown)
    XCTAssertEqual(view.drawn, Self.splitDown)
    editor.cancel()
    XCTAssertNil(view.drawn)
  }

  // MARK: - Helpers

  /// The Programs page with this program's form open. Nil opens a new program's.
  private func openProgramForm(_ program: TerminalProgram?) async throws {
    try await open(search: "")
    if let program {
      try await assertAsync(
        true, await owner.saveProgram(program, replacing: nil, expected: try owner.source()))
    }
    model.select(SettingsNavigationModel.programsCategory)
    await model.openProgram(program, configuration: owner).value
  }

  /// The form saves the program before it records, so the recorder opens a moment after the press.
  private func recordFromForm() async throws {
    try await press("programs.keys")
    try await waitUntil { self.editor.open != nil }
  }

  private func assertComesIntoView(_ open: (KeybindingsEditor) -> Void) async throws {
    try await self.open(
      search: "",
      keymap: #"[{"context": "Workspace", "bindings": {"cmd-e": "workspace_tab.create"}}]"#)
    let scrollView = try XCTUnwrap(listScrollView(in: try XCTUnwrap(window.contentView)))
    try await scroll(scrollView, to: 2500)

    open(editor)

    try await waitUntil { self.isInView("keybinding.strip.cancel", of: scrollView) }
    XCTAssertNotNil(element("keybinding.\(try XCTUnwrap(editor.openID))"))
    // Nor is the action's name under the search.
    try await waitUntil {
      guard let name = self.frame("keybinding.\(Self.newTab)"),
        let search = self.frame(Self.search)
      else { return false }
      return name.maxY < search.minY
    }
  }

  /// Scrolls the page, far enough that the first rows are no longer drawn.
  private func scroll(_ scrollView: NSScrollView, to offset: CGFloat) async throws {
    // A scroll bar moves the clip view itself, without a scroll event.
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    try await waitUntil {
      self.element("keybinding.\(Self.firstRow)") == nil
        && self.element("keybinding.\(Self.newTab)") == nil
    }
  }

  private func isInView(_ identifier: String, of scrollView: NSScrollView) -> Bool {
    guard let frame = frame(identifier) else { return false }
    let visible = window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil))
    return visible.insetBy(dx: -1, dy: -1).contains(frame)
  }

  private func textField(placeholder: String, in view: NSView?) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable, field.placeholderString == placeholder {
      return field
    }
    return view?.subviews.lazy.compactMap { self.textField(placeholder: placeholder, in: $0) }.first
  }

  private func listScrollView(in view: NSView) -> NSScrollView? {
    let found = view.subviews.compactMap { ($0 as? NSScrollView) ?? listScrollView(in: $0) }
    return found.max {
      ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
    }
  }

  private func installMenu(newTab: MenuTarget) -> () -> Void {
    let menu = NSMenu()
    let submenu = NSMenu()
    let item = submenu.addItem(
      withTitle: "New Tab", action: #selector(MenuTarget.run), keyEquivalent: "t")
    item.target = newTab
    menu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = submenu
    let previous = NSApp.mainMenu
    NSApp.mainMenu = menu
    return { NSApp.mainMenu = previous }
  }

  private final class MenuTarget: NSObject {
    private(set) var count = 0
    @objc func run() { count += 1 }
  }
}

/// Reads `openID` again as soon as it hears of a change, which is before the new value is stored.
@MainActor
private final class RedrawnWhileSet {
  private(set) var drawn: String?
  private let editor: KeybindingsEditor

  init(_ editor: KeybindingsEditor) { self.editor = editor }

  func draw() {
    withObservationTracking {
      drawn = editor.openID
    } onChange: { [weak self] in
      MainActor.assumeIsolated { self?.draw() }
    }
  }
}
