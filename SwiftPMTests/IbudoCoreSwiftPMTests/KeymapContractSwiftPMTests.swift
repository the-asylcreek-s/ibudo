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
          "Pane",
          "TerminalPane",
          "SshPane",
          "BrowserPane",
          "FilePreviewPane",
          "DiffPane",
          "GitPanel",
          "FileTreePanel",
          "SnippetsPanel",
          "Composer",
          "FloatingPane",
          "Popup",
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

  @Test
  func keymapPreservesMixedBindingEntriesWhileExposingRegularBindings() {
    let regular = KeymapBinding(
      context: .workspace,
      shortcut: Shortcut("cmd-p"),
      value: .action("command_palette.open", payload: [:])
    )
    let leader = LeaderKeymapBinding(
      context: .workspace,
      sequence: LeaderSequence(keys: ["g", ShortcutKeyName.returnKey]),
      value: .action("git.open", payload: ["target": .string("status")])
    )
    let keymap = IbudoKeymap(bindingEntries: [.regular(regular), .leader(leader)])

    #expect(keymap.bindings == [regular])
    #expect(keymap.leaderBindings == [leader])
    #expect(keymap.bindingEntries == [.regular(regular), .leader(leader)])
    #expect(
      keymap.bindingEntries.map(\.trigger) == [
        .shortcut(Shortcut("cmd-p")),
        .leaderSequence(LeaderSequence(keys: ["g", ShortcutKeyName.returnKey])),
      ])
  }

  @Test
  func mutatingRegularBindingsRebuildsOrderedEntries() {
    let original = KeymapBinding(
      context: .workspace,
      shortcut: Shortcut("cmd-p"),
      value: .action("command_palette.open", payload: [:])
    )
    let leader = LeaderKeymapBinding(
      context: .workspace,
      sequence: LeaderSequence(keys: ["g", ShortcutKeyName.returnKey]),
      value: .action("git.open", payload: [:])
    )
    let replacement = KeymapBinding(
      context: .settings,
      shortcut: Shortcut("cmd-,"),
      value: .action("settings.open", payload: [:])
    )
    var keymap = IbudoKeymap(bindingEntries: [.regular(original), .leader(leader)])

    keymap.bindings = [replacement]

    #expect(keymap.bindings == [replacement])
    #expect(keymap.leaderBindings == [])
    #expect(keymap.bindingEntries == [.regular(replacement)])
  }

  @Test
  func mutatingOrderedEntriesUpdatesDerivedBindings() {
    let regular = KeymapBinding(
      context: .workspace,
      shortcut: Shortcut("cmd-p"),
      value: .action("command_palette.open", payload: [:])
    )
    let leader = LeaderKeymapBinding(
      context: .workspace,
      sequence: LeaderSequence(keys: ["g", ShortcutKeyName.returnKey]),
      value: .action("git.open", payload: [:])
    )
    var keymap = IbudoKeymap(bindings: [regular])

    keymap.bindingEntries = [.leader(leader)]

    #expect(keymap.bindings == [])
    #expect(keymap.leaderBindings == [leader])
    #expect(keymap.bindingEntries == [.leader(leader)])
  }

  @Test
  func mutatingLeaderBindingsUpdatesOrderedEntries() {
    let regular = KeymapBinding(
      context: .workspace,
      shortcut: Shortcut("cmd-p"),
      value: .action("command_palette.open", payload: [:])
    )
    let originalLeader = LeaderKeymapBinding(
      context: .workspace,
      sequence: LeaderSequence(keys: ["g", ShortcutKeyName.returnKey]),
      value: .action("git.open", payload: [:])
    )
    let replacementLeader = LeaderKeymapBinding(
      context: .settings,
      sequence: LeaderSequence(keys: ["s"]),
      value: .action("settings.open", payload: [:])
    )
    var keymap = IbudoKeymap(bindingEntries: [.leader(originalLeader), .regular(regular)])

    keymap.leaderBindings = [replacementLeader]

    #expect(keymap.bindings == [regular])
    #expect(keymap.leaderBindings == [replacementLeader])
    #expect(keymap.bindingEntries == [.leader(replacementLeader), .regular(regular)])
  }
}
