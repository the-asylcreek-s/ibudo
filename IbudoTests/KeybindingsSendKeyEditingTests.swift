import AppKit
import IbudoCommands
import IbudoCore
import XCTest

/// Keys sent to the terminal, added and changed in the real Settings window. The keys to send are
/// ones that read the same on every keyboard layout.
@MainActor
final class KeybindingsSendKeyEditingTests: KeybindingsEditingTestCase {
  private static let add = "input.send_key|add"
  private static let row = "input.send_key|TerminalPane|cmd-l"
  private static let keymap =
    #"[{"context": "TerminalPane", "bindings": {"cmd-l": ["input.send_key", {"key": "alt-z"}]}}]"#

  func testAddingAsksForTheKeyToSendAndThenTheKeys() async throws {
    try await open(search: "send keys")

    try await press("keybinding.addSendKey")
    XCTAssertEqual(editor.open?.editsSentKey, true)
    send("\u{1B}", 53)
    try await waitUntil { self.element("keybinding.keys.\(Self.add)") != nil }
    send("l", 37, .command)

    try await waitUntil { self.note == "⌘l sends Esc." }
    XCTAssertNil(editor.open)
    XCTAssertEqual(sentKey("cmd-l"), "escape")
    XCTAssertTrue(
      try keymapText().contains(#""cmd-l": ["input.send_key", { "key": "escape" }]"#))
    try await waitUntil { self.element("keybinding.\(Self.row)") != nil }
    try await waitUntil { self.element("keybinding.addSendKey") != nil }
  }

  func testTheSentKeyAndThePressedKeysChangeApart() async throws {
    try await open(search: "send keys", keymap: Self.keymap)
    try await waitUntil { self.element("keybinding.\(Self.row)") != nil }
    let title = try XCTUnwrap(element("keybinding.\(Self.row)") as? NSObject)
    XCTAssertEqual(accessibilityText(title), "Send Option Z, Terminals, Command L")

    for (characters, keyCode, flags, key, note) in [
      ("!", UInt16(18), NSEvent.ModifierFlags.shift, "shift-1", "⌘l sends ⇧1."),
      ("\u{F729}", 115, [], "home", "⌘l sends Home."),
      ("\u{F72C}", 116, [], "page-up", "⌘l sends Page Up."),
    ] {
      try await press("keybinding.sent.\(Self.row)")
      send(characters, keyCode, flags)
      try await waitUntil { self.note == note }
      XCTAssertEqual(sentKey("cmd-l"), key)
    }

    let saved = try keymapText()
    try await press("keybinding.sent.\(Self.row)")
    send("\u{F72C}", 116)
    XCTAssertNil(editor.open, "The same key has nothing to save")
    XCTAssertEqual(try keymapText(), saved)

    try await press("keybinding.sent.\(Self.row)")
    try await press("keybinding.keys.\(Self.row)")
    XCTAssertEqual(editor.open?.editsSentKey, false)
    send("u", 32, .command)
    try await waitUntil { self.note == "⌘u sends Page Up." }
    XCTAssertEqual(sentKey("cmd-u"), "page-up")
    XCTAssertNil(action("cmd-l", in: .terminalPane))
  }

  func testAnyKeyIsSentButNotOneTheTerminalCannotGet() async throws {
    try await open(search: "send keys")
    let before = try keymapText()

    try await press("keybinding.addSendKey")
    send("\u{F704}", 122)
    XCTAssertEqual(editor.open?.message, "ibùdó can't send that key.")
    XCTAssertEqual(editor.open?.editsSentKey, true)
    send("\t", 48)
    XCTAssertEqual(editor.open?.sent, InputKeyStroke("tab"))
    XCTAssertEqual(editor.open?.editsSentKey, false)
    try await press("keybinding.strip.cancel")
    XCTAssertNil(editor.open)

    try await press("keybinding.addSendKey")
    send("\u{1B}", 53)
    send("\u{1B}", 53, isRepeat: true)
    XCTAssertNotNil(editor.open, "A held Escape does not cancel the step it started")
    send("\u{1B}", 53)
    XCTAssertNil(editor.open)
    XCTAssertEqual(try keymapText(), before)
  }

  func testTakenKeysAskAndABrokenFileTurnsSendingOff() async throws {
    try await open(search: "send keys", keymap: Self.keymap)
    let before = try keymapText()

    try await press("keybinding.addSendKey")
    send("\t", 48)
    send("t", 17, .command)
    try await waitUntil { self.element("keybinding.strip.replace") != nil }
    XCTAssertEqual(try keymapText(), before, "Nothing is saved while it asks")
    try await press("keybinding.strip.replace")
    try await waitUntil { self.note == "⌘t sends Tab." }
    XCTAssertEqual(sentKey("cmd-t"), "tab")
    XCTAssertNil(action("cmd-t", in: .workspace))

    try writeKeymap("not JSON")
    _ = await owner.reloadFiles()
    try await waitUntil { self.isEnabled("keybinding.addSendKey") == false }
    XCTAssertEqual(isEnabled("keybinding.sent.\(Self.row)"), false)
  }

  private func sentKey(_ keys: String) -> String? {
    let binding = routing.shortcutMap.binding(for: Shortcut(keys), in: .terminalPane)
    guard case .string(let key) = binding?.payload["key"] else { return nil }
    return key
  }
}
