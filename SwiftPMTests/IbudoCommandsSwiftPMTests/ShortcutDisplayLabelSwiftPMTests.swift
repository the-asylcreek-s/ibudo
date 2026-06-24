import IbudoCommands
import IbudoCore
import Testing

struct ShortcutDisplayLabelSwiftPMTests {
  @Test
  func shortcutBindingLabelPreservesRegularShortcutLabel() {
    let binding = ResolvedShortcut(
      context: .workspace,
      shortcut: Shortcut("cmd-shift-p"),
      actionID: "command_palette.open",
      payload: [:]
    )

    expectEqual(
      ShortcutDisplayLabel.label(
        for: .shortcut(binding),
        regularShortcutLabel: { "regular:\($0.normalized)" }
      ),
      "regular:cmd-shift-p"
    )
  }

  @Test
  func shortcutBindingLabelUsesSymbolicLeaderSequence() {
    let binding = ResolvedLeaderShortcut(
      context: .workspace,
      sequence: LeaderSequence(keys: ["w", "c"]),
      actionID: "workspace_tab.close",
      payload: [:]
    )

    expectEqual(
      ShortcutDisplayLabel.label(
        for: .leader(binding),
        regularShortcutLabel: \.normalized
      ),
      "<leader> w c"
    )
  }

  @Test
  func actionLabelsPreferRegularShortcutOverLeaderSequence() throws {
    let map = try shortcutMap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["p"]),
            value: .action("command_palette.open", payload: [:])
          )),
        .regular(
          KeymapBinding(
            context: .workspace,
            shortcut: Shortcut("cmd-p"),
            value: .action("command_palette.open", payload: [:])
          )),
      ])

    expectEqual(
      ShortcutDisplayLabel.actionLabels(
        from: map,
        regularShortcutLabel: \.normalized
      )["command_palette.open"],
      "cmd-p"
    )
  }

  @Test
  func actionLabelsFallBackToLeaderSequenceWhenRegularShortcutIsMissing() throws {
    let map = try shortcutMap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w", "n"]),
            value: .action("workspace_tab.create", payload: [:])
          ))
      ])

    expectEqual(
      ShortcutDisplayLabel.actionLabels(
        from: map,
        regularShortcutLabel: \.normalized
      )["workspace_tab.create"],
      "<leader> w n"
    )
  }

  private func shortcutMap(bindingEntries: [KeymapBindingEntry]) throws -> EffectiveShortcutMap {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: bindingEntries),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    return result.map
  }
}
