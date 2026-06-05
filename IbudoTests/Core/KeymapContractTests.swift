import IbudoCore
import XCTest

final class KeymapContractTests: XCTestCase {
  func testKeymapContextsStayStable() {
    XCTAssertEqual(
      KeymapContext.allCases.map(\.rawValue),
      [
        "Workspace",
        "WorkspaceTab",
        "TerminalPane",
        "SshPane",
        "FilePreviewPane",
        "ChangesPane",
        "GitPanel",
        "FileTreePanel",
        "SnippetsPanel",
        "Composer",
        "Settings",
        "CommandPalette",
      ])
  }

  func testShortcutNormalizesToLowercase() {
    XCTAssertEqual(Shortcut("CMD-Shift-P").normalized, "cmd-shift-p")
  }

  func testShortcutNormalizesNamedKeyAliases() {
    XCTAssertEqual(Shortcut("cmd-enter"), Shortcut("cmd-return"))
    XCTAssertTrue(ShortcutKeyName.controlKeys.contains(ShortcutKeyName.returnKey))
    XCTAssertTrue(ShortcutKeyName.nativeTextInputOwnedShortcuts.contains(Shortcut("cmd-left")))
  }

  func testShortcutNormalizesHyphenKey() {
    XCTAssertEqual(Shortcut("cmd--").normalized, "cmd--")
    XCTAssertEqual(Shortcut("cmd-shift--").normalized, "cmd-shift--")
  }

  func testShortcutKeyNamesOwnSupportedAppKitKeyCodes() {
    XCTAssertEqual(ShortcutKeyName.keyName(forKeyCode: 36), ShortcutKeyName.returnKey)
    XCTAssertEqual(ShortcutKeyName.keyName(forKeyCode: 76), ShortcutKeyName.returnKey)
    XCTAssertEqual(ShortcutKeyName.keyName(forKeyCode: 51), ShortcutKeyName.backspace)
    XCTAssertEqual(ShortcutKeyName.keyName(forKeyCode: 117), ShortcutKeyName.delete)
  }

  func testShortcutKeyNamesOwnPrintableKeyCodeFallbacks() {
    XCTAssertEqual(ShortcutKeyName.baseKeyName(forKeyCode: 27), "-")
    XCTAssertEqual(ShortcutKeyName.baseKeyName(forKeyCode: 43), ",")
    XCTAssertEqual(ShortcutKeyName.baseKeyName(forKeyCode: 67), "*")
    XCTAssertEqual(ShortcutKeyName.baseKeyName(forKeyCode: 69), "+")
    XCTAssertEqual(ShortcutKeyName.baseKeyName(forKeyCode: 82), "0")
  }

  func testShortcutKeyNamesOwnSupportedKeyValidation() {
    XCTAssertTrue(ShortcutKeyName.isSupportedShortcutKey("p"))
    XCTAssertTrue(ShortcutKeyName.isSupportedShortcutKey("return"))
    XCTAssertTrue(ShortcutKeyName.isSupportedShortcutKey("enter"))
    XCTAssertFalse(ShortcutKeyName.isSupportedShortcutKey("pageup"))
    XCTAssertTrue(ShortcutKeyName.requiresModifier("p"))
    XCTAssertFalse(ShortcutKeyName.requiresModifier("return"))
  }

  func testNativeTextInputOwnsDeletionShortcuts() {
    for shortcut in [
      Shortcut("backspace"),
      Shortcut("delete"),
      Shortcut("option-backspace"),
      Shortcut("option-delete"),
      Shortcut("cmd-backspace"),
      Shortcut("cmd-delete"),
    ] {
      XCTAssertTrue(ShortcutKeyName.nativeTextInputOwnedShortcuts.contains(shortcut))
    }
  }

  func testShortcutNormalizesModifierAliasesAndOrder() {
    XCTAssertEqual(Shortcut("shift-command-a"), Shortcut("cmd-shift-a"))
    XCTAssertEqual(Shortcut("alt-control-a"), Shortcut("ctrl-option-a"))
  }

  func testDisabledBindingHasNoActionIDOrPayload() {
    let value = KeymapBindingValue.disabled

    XCTAssertNil(value.actionID)
    XCTAssertEqual(value.payload, [:])
  }

  func testActionBindingExposesActionIDAndPayload() {
    let value = KeymapBindingValue.action(
      "git.discard_selected",
      payload: ["target": .string("selection")]
    )

    XCTAssertEqual(value.actionID, "git.discard_selected")
    XCTAssertEqual(value.payload, ["target": .string("selection")])
  }
}
