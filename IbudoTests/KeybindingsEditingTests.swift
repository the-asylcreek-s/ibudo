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

  func testRecordedKeysRunAtOnceAndUndoByButtonAndEditUndo() async throws {
    try await open(search: "split down")
    let before = try keymapText()

    try await press("keybinding.keys.\(Self.splitDown)")
    send("e", 14, .command)
    try await waitUntil { self.action("cmd-e", in: .pane) == "pane.split_down" }
    XCTAssertNil(action("cmd-shift-d", in: .pane))
    try await waitUntil { self.note == "Split Down is ⌘E." }
    XCTAssertNil(editor.open)

    undoButton?.performClick(nil)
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
    try await waitUntil { self.message?.hasPrefix("⌘W is already Close Pane.") == true }
    XCTAssertTrue(window.isVisible)
    send("\u{1B}", 53)
    XCTAssertNil(editor.open)

    try await press("keybinding.keys.\(Self.splitDown)")
    send("t", 17, .command)
    try await waitUntil { self.message?.hasPrefix("⌘T is already New Tab.") == true }
    XCTAssertEqual(target.count, 0)

    send("\r", 36)
    try await waitUntil { self.note == "Split Down is ⌘T." }
    send("t", 17, .command, isRepeat: true)
    XCTAssertEqual(target.count, 0, "⌘T is still held after it was recorded")
    send("t", 17, .command)
    XCTAssertEqual(target.count, 1, "The menu runs ⌘T once nothing is recording")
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
      try await waitUntil { self.note == "Split Down is ⌘T." }
      XCTAssertNil(action("cmd-t", in: .workspace))
      undoButton?.performClick(nil)
      try await waitUntil { self.note == nil }
    }
  }

  func testShiftCommandOnANumberedRowWritesWhatTheKeyboardTypes() async throws {
    try await open(search: "go to tab")
    let typed = (1...9).map { typedKeys(number: $0, [.maskCommand, .maskShift]) }

    try await press("keybinding.keys.workspace_tab.goto|Workspace|cmd-1")
    send(Shortcut.components(from: typed[0])!.key, 18, [.command, .shift])
    try await waitUntil { self.note?.hasPrefix("Go to Tab 1–9 is ⇧⌘") == true }

    for (number, keys) in zip(1...9, typed) {
      let binding = routing.shortcutMap.binding(for: Shortcut(keys), in: .workspace)
      XCTAssertEqual(binding?.payload["index"], .number(Double(number)), keys)
    }
    XCTAssertNil(action("cmd-1", in: .workspace))
    XCTAssertEqual(editor.edits?.row("workspace_tab.goto|Workspace|\(typed[0])")?.isNumbered, true)
  }

  func testAddAnotherRemoveAndBothResetsAndPlace() async throws {
    try await open(search: "split down")

    try await press("keybinding.keys.\(Self.splitDown)")
    try await press("keybinding.strip.addAnother")
    send("e", 14, .command)
    try await waitUntil { self.action("cmd-e", in: .pane) == "pane.split_down" }
    XCTAssertEqual(action("cmd-shift-d", in: .pane), "pane.split_down")

    let added = "pane.split_down|Pane|cmd-e"
    try await press("keybinding.keys.\(added)")
    try await press("keybinding.strip.remove")
    try await waitUntil { self.note == "Split Down removed." }
    XCTAssertNil(action("cmd-e", in: .pane))

    var results: [String] = []
    for identifier in ["keybinding.reset.", "keybinding.strip.reset"] {
      try await press("keybinding.keys.\(Self.splitDown)")
      send("e", 14, .command)
      try await waitUntil { self.action("cmd-e", in: .pane) == "pane.split_down" }
      try await waitUntil { self.element("keybinding.reset.\(added)") != nil }
      if identifier.hasSuffix(".") {
        try await press(identifier + added)
      } else {
        try await press("keybinding.keys.\(added)")
        try await press(identifier)
      }
      try await waitUntil { self.note == "Split Down is back to ⇧⌘D." }
      results.append(try keymapText())
    }
    XCTAssertEqual(results[0], results[1])

    editor.setPlace(.browserPane, id: Self.splitDown)
    try await waitUntil { self.note == "Split Down: Browser." }
    XCTAssertEqual(action("cmd-shift-d", in: .browserPane), "pane.split_down")
    editor.setPlace(.pane, id: "browser.reload|BrowserPane|cmd-r")
    try await waitUntil { self.note == "Reload: Panes." }
    XCTAssertEqual(action("cmd-r", in: .browserPane), "browser.reload")
    XCTAssertEqual(action("cmd-r", in: .pane), "browser.reload")
  }

  func testUndoAfterSearchingUndoesTheChangeAndNotTheSearch() async throws {
    try await open(search: "")
    let before = try keymapText()
    let search = try XCTUnwrap(textField(placeholder: "Search", in: window.contentView))
    XCTAssertTrue(window.makeFirstResponder(search))
    (window.firstResponder as? NSTextView)?.insertText(
      "split down", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await waitUntil { self.model.keybindingSearch == "split down" }

    editor.setPlace(.browserPane, id: Self.splitDown)
    try await waitUntil { self.note == "Split Down: Browser." }
    XCTAssertTrue(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)

    try await waitUntil { self.note == nil }
    XCTAssertEqual(try keymapText(), before)
    XCTAssertEqual(model.keybindingSearch, "split down")
  }

  func testARefusalStaysWhileTheKeysAreLetGo() async throws {
    try await open(search: "go to tab")
    try await press("keybinding.keys.workspace_tab.goto|Workspace|cmd-1")

    send("k", 40, [.command, .shift])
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
    XCTAssertEqual(message?.hasPrefix("⇧⌘D is already New Tab."), true)
    editor.setPlace(.browserPane, id: row)

    XCTAssertEqual(editor.open?.place, .browserPane)
    guard case .record = editor.open?.step else { return XCTFail("The row should ask for keys") }
    XCTAssertEqual(try keymapText(), before)
  }

  func testAnActionWithoutAKeybindingIsAdded() async throws {
    try await open(search: "new workspace")
    model.keybindingFilter = .allActions
    let found = editor.edits?.list.results(filter: .allActions, search: "new workspace")
    let row = try XCTUnwrap(found?.sections.first?.rows.first)
    XCTAssertNil(row.context)

    try await press("keybinding.keys.\(row.id)")
    send("u", 32, [.command, .option])
    try await waitUntil { self.note == "\(row.title) is ⌥⌘U." }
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
    model.keybindingSearch = ""
    try await waitUntil { self.isEnabled("keymap.leader") == true }
  }

  func testTheLeaderKeyIsRecordedRefusedAndUndone() async throws {
    try await open(
      search: "", keymap: #"[{"context": "Workspace", "bindings": {"ctrl-b": "pane.split_down"}}]"#)
    let before = owner.current.config.keymap.leader
    let config = owner.current.paths.configURL
    let written = try String(contentsOf: config, encoding: .utf8)
    XCTAssertTrue(written.contains("leader = "))

    try await press("keymap.leader")
    send("b", 11, .control)
    try await waitUntil {
      self.editor.open?.message
        == "⌃B is already Split Down. Change that keybinding first."
    }
    XCTAssertEqual(owner.current.config.keymap.leader, before)

    send("y", 16, .control)
    try await waitUntil { self.note == "The leader key is ⌃Y." }
    XCTAssertEqual(owner.current.config.keymap.leader, Shortcut("ctrl-y"))
    XCTAssertTrue(owner.isChanged(.leader))

    undoButton?.performClick(nil)
    try await waitUntil { self.note == nil }
    XCTAssertEqual(owner.current.config.keymap.leader, before)
    XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), written)

    try FileManager.default.removeItem(at: config)
    try await press("keymap.leader")
    send("y", 16, .control)
    try await waitUntil { self.editor.open?.message != nil }
    XCTAssertEqual(editor.open?.message?.hasPrefix("The source file is missing."), true)
  }

  func testARowOpenedOffScreenComesIntoViewAfterTheScrollBarWasDragged() async throws {
    try await open(search: "")
    let scrollView = try XCTUnwrap(listScrollView(in: try XCTUnwrap(window.contentView)))
    // A scroll bar moves the clip view itself, without a scroll event.
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1500))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    try await waitUntil { self.element("keybinding.\(Self.newTab)") == nil }

    editor.record(Self.newTab)

    try await waitUntil { self.isInView("keybinding.strip.cancel", of: scrollView) }
    XCTAssertNotNil(element("keybinding.\(Self.newTab)"))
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

  private var undoButton: NSButton? { toolbarTitle?.arrangedSubviews[2] as? NSButton }

  private func typedKeys(number: Int, _ flags: CGEventFlags) -> String {
    let codes: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    let event = CGEvent(keyboardEventSource: nil, virtualKey: codes[number - 1], keyDown: true)!
    event.flags = flags
    return ShortcutEventAdapter.keyEvent(from: NSEvent(cgEvent: event)!)!.shortcut.normalized
  }

  private func isInView(_ identifier: String, of scrollView: NSScrollView) -> Bool {
    guard let frame = element(identifier)?.accessibilityFrame?() else { return false }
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
