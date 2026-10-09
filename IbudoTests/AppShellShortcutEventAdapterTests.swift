import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoAppShell

final class AppShellShortcutEventAdapterTests: XCTestCase {
  func testCommandPNormalizesAsCommandShortcut() throws {
    let event = try keyDown(
      characters: "p",
      charactersIgnoringModifiers: "p",
      keyCode: 35,
      modifiers: .command
    )

    XCTAssertEqual(
      ShortcutEventAdapter.keyEvent(from: event),
      ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    )
  }

  func testLeftArrowNormalizesAsLeftShortcut() throws {
    let event = try keyDown(
      characters: leftArrowCharacter,
      charactersIgnoringModifiers: leftArrowCharacter,
      keyCode: 123
    )

    XCTAssertEqual(
      ShortcutEventAdapter.keyEvent(from: event),
      ShortcutKeyEvent(shortcut: Shortcut("left"), isTextInput: false)
    )
  }

  func testPlainPrintableCharacterIsTextInput() throws {
    let event = try keyDown(characters: "a", charactersIgnoringModifiers: "a", keyCode: 0)

    XCTAssertEqual(
      ShortcutEventAdapter.keyEvent(from: event),
      ShortcutKeyEvent(shortcut: Shortcut("a"), isTextInput: true)
    )
  }

  func testCapsLockAndComposedPrintableTextRemainNativeInput() throws {
    for (characters, modifiers) in [("A", NSEvent.ModifierFlags.capsLock),
      ("e\u{301}", NSEvent.ModifierFlags()), ("1", NSEvent.ModifierFlags.numericPad)] {
      let event = try keyDown(characters: characters, charactersIgnoringModifiers: "a",
        keyCode: 0, modifiers: modifiers)
      XCTAssertTrue(try XCTUnwrap(ShortcutEventAdapter.keyEvent(from: event)).isTextInput)
    }
  }

  func testOptionPrintableCharacterIsTextInput() throws {
    let event = try keyDown(
      characters: "´",
      charactersIgnoringModifiers: "e",
      keyCode: 14,
      modifiers: .option
    )

    XCTAssertEqual(
      ShortcutEventAdapter.keyEvent(from: event),
      ShortcutKeyEvent(shortcut: Shortcut("option-e"), isTextInput: true)
    )
  }

  func testReturnKeyMatchesDefaultGitCommitShortcut() throws {
    let event = try keyDown(
      characters: "\r",
      charactersIgnoringModifiers: "\r",
      keyCode: 36,
      modifiers: .command
    )

    XCTAssertEqual(
      ShortcutEventAdapter.keyEvent(from: event)?.shortcut,
      IbudoKeymap.defaults.bindings.first { $0.value.actionID == "git.commit" }?.shortcut
    )
  }

  func testSupportedNamedKeysMatchLoaderCanonicalShortcuts() throws {
    let cases: [(rawShortcut: String, characters: String, keyCode: UInt16)] = [
      ("cmd-return", "\r", 36),
      ("cmd-enter", "\r", 76),
      ("cmd-tab", "\t", 48),
      ("cmd-backspace", "\u{7F}", 51),
      ("cmd-delete", String(UnicodeScalar(NSDeleteFunctionKey)!), 117),
      ("cmd-space", " ", 49),
      ("cmd-left", leftArrowCharacter, 123),
      ("cmd-right", String(UnicodeScalar(NSRightArrowFunctionKey)!), 124),
      ("cmd-down", String(UnicodeScalar(NSDownArrowFunctionKey)!), 125),
      ("cmd-up", String(UnicodeScalar(NSUpArrowFunctionKey)!), 126),
      ("cmd-escape", "\u{1B}", 53),
    ]

    for testCase in cases {
      let loadedShortcut = try loadedShortcut(for: testCase.rawShortcut)
      let event = try keyDown(
        characters: testCase.characters,
        charactersIgnoringModifiers: testCase.characters,
        keyCode: testCase.keyCode,
        modifiers: .command
      )

      XCTAssertEqual(
        ShortcutEventAdapter.keyEvent(from: event)?.shortcut,
        loadedShortcut,
        testCase.rawShortcut
      )
    }
  }

  func testPrintablePunctuationKeysMatchLoaderCanonicalShortcuts() throws {
    let cases: [(rawShortcut: String, characters: String, keyCode: UInt16)] = [
      ("cmd-,", ",", 43),
      ("cmd-.", ".", 47),
      ("cmd-/", "/", 44),
      ("cmd-\\", "\\", 42),
      ("cmd-[", "[", 33),
      ("cmd-]", "]", 30),
      ("cmd-=", "=", 24),
      ("cmd--", "-", 27),
      ("cmd-`", "`", 50),
      ("cmd-+", "+", 69),
      ("cmd-*", "*", 67),
    ]

    for testCase in cases {
      let loadedShortcut = try loadedShortcut(for: testCase.rawShortcut)
      let event = try keyDown(
        characters: testCase.characters,
        charactersIgnoringModifiers: testCase.characters,
        keyCode: testCase.keyCode,
        modifiers: .command
      )

      XCTAssertEqual(
        ShortcutEventAdapter.keyEvent(from: event)?.shortcut,
        loadedShortcut,
        testCase.rawShortcut
      )
    }
  }

  func testPrintableKeyCodeFallbackHandlesEmptyCharacterEvents() throws {
    let cases: [(rawShortcut: String, keyCode: UInt16)] = [
      ("cmd-+", 69),
      ("cmd-*", 67),
      ("cmd-0", 82),
    ]

    for testCase in cases {
      let loadedShortcut = try loadedShortcut(for: testCase.rawShortcut)
      let event = try keyDown(
        characters: "",
        charactersIgnoringModifiers: "",
        keyCode: testCase.keyCode,
        modifiers: .command
      )

      XCTAssertEqual(
        ShortcutEventAdapter.keyEvent(from: event)?.shortcut,
        loadedShortcut,
        testCase.rawShortcut
      )
    }
  }

  private func keyDown(
    characters: String,
    charactersIgnoringModifiers: String,
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: charactersIgnoringModifiers,
        isARepeat: false,
        keyCode: keyCode
      ))
  }

  private var leftArrowCharacter: String {
    String(UnicodeScalar(NSLeftArrowFunctionKey)!)
  }

  private func loadedShortcut(for rawShortcut: String) throws -> Shortcut {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-adapter-loader-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("keymap.jsonc")
    let escapedShortcut =
      rawShortcut
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    try """
    [
      {
        "context": "Workspace",
        "bindings": {
          "\(escapedShortcut)": "command_palette.open"
        }
      }
    ]
    """.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoKeymapLoader().loadKeymap(from: url)
    XCTAssertEqual(result.state, .loaded, rawShortcut)
    return try XCTUnwrap(result.keymap.bindings.first?.shortcut)
  }
}
