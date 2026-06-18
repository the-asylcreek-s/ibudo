import IbudoCore
import Testing

@Suite("KeymapContract")
struct KeymapContractSwiftPMTests {
  @Test
  func keymapContextsStayStable() {
    #expect(
      KeymapContext.allCases.map(\.rawValue)
        == [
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

  @Test
  func shortcutNormalizesToLowercase() {
    #expect(Shortcut("CMD-Shift-P").normalized == "cmd-shift-p")
  }

  @Test
  func shortcutNormalizesNamedKeyAliases() {
    #expect(Shortcut("cmd-enter") == Shortcut("cmd-return"))
    #expect(ShortcutKeyName.controlKeys.contains(ShortcutKeyName.returnKey))
    #expect(ShortcutKeyName.nativeTextInputOwnedShortcuts.contains(Shortcut("cmd-left")))
  }

  @Test
  func shortcutNormalizesHyphenKey() {
    #expect(Shortcut("cmd--").normalized == "cmd--")
    #expect(Shortcut("cmd-shift--").normalized == "cmd-shift--")
  }

  @Test
  func shortcutKeyNamesOwnSupportedAppKitKeyCodes() {
    #expect(ShortcutKeyName.keyName(forKeyCode: 36) == ShortcutKeyName.returnKey)
    #expect(ShortcutKeyName.keyName(forKeyCode: 76) == ShortcutKeyName.returnKey)
    #expect(ShortcutKeyName.keyName(forKeyCode: 51) == ShortcutKeyName.backspace)
    #expect(ShortcutKeyName.keyName(forKeyCode: 117) == ShortcutKeyName.delete)
  }

  @Test
  func shortcutKeyNamesOwnPrintableKeyCodeFallbacks() {
    #expect(ShortcutKeyName.baseKeyName(forKeyCode: 27) == "-")
    #expect(ShortcutKeyName.baseKeyName(forKeyCode: 43) == ",")
    #expect(ShortcutKeyName.baseKeyName(forKeyCode: 67) == "*")
    #expect(ShortcutKeyName.baseKeyName(forKeyCode: 69) == "+")
    #expect(ShortcutKeyName.baseKeyName(forKeyCode: 82) == "0")
  }

  @Test
  func shortcutKeyNamesOwnSupportedKeyValidation() {
    #expect(ShortcutKeyName.isSupportedShortcutKey("p"))
    #expect(ShortcutKeyName.isSupportedShortcutKey("return"))
    #expect(ShortcutKeyName.isSupportedShortcutKey("enter"))
    #expect(!ShortcutKeyName.isSupportedShortcutKey("pageup"))
    #expect(ShortcutKeyName.requiresModifier("p"))
    #expect(!ShortcutKeyName.requiresModifier("return"))
  }

  @Test
  func nativeTextInputOwnsDeletionShortcuts() {
    for shortcut in [
      Shortcut("backspace"),
      Shortcut("delete"),
      Shortcut("option-backspace"),
      Shortcut("option-delete"),
      Shortcut("cmd-backspace"),
      Shortcut("cmd-delete"),
    ] {
      #expect(ShortcutKeyName.nativeTextInputOwnedShortcuts.contains(shortcut))
    }
  }

  @Test
  func shortcutNormalizesModifierAliasesAndOrder() {
    #expect(Shortcut("shift-command-a") == Shortcut("cmd-shift-a"))
    #expect(Shortcut("alt-control-a") == Shortcut("ctrl-option-a"))
  }

  @Test
  func disabledBindingHasNoActionIDOrPayload() {
    let value = KeymapBindingValue.disabled

    #expect(value.actionID == nil)
    #expect(value.payload == [:])
  }

  @Test
  func actionBindingExposesActionIDAndPayload() {
    let value = KeymapBindingValue.action(
      "git.discard_selected",
      payload: ["target": .string("selection")]
    )

    #expect(value.actionID == "git.discard_selected")
    #expect(value.payload == ["target": .string("selection")])
  }
}
