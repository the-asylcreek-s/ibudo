import IbudoCommands
import IbudoCore
import Testing

struct ShortcutDisplayLabelSwiftPMTests {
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

  @Test
  func displayDrawsChordAsOneStrokeWithMenuSymbols() throws {
    let map = try shortcutMap(bindingEntries: [
      .regular(
        KeymapBinding(
          context: .workspace, shortcut: Shortcut("cmd-shift-d"),
          value: .action("pane.split_down", payload: [:])))
    ])

    expectEqual(
      display(for: ActionRequest(id: "pane.split_down"), in: map),
      ShortcutDisplay(strokes: [["⇧", "⌘", "d"]])
    )
  }

  @Test
  func displayDrawsLeaderSequenceAfterConfiguredLeader() throws {
    let entries: [KeymapBindingEntry] = [
      .leader(
        LeaderKeymapBinding(
          context: .workspace, sequence: LeaderSequence(keys: ["w", "n"]),
          value: .action("workspace_tab.create", payload: [:])))
    ]

    expectEqual(
      display(
        for: ActionRequest(id: "workspace_tab.create"),
        in: try shortcutMap(bindingEntries: entries, leader: "ctrl-.")),
      ShortcutDisplay(strokes: [["⌃", "."], ["w"], ["n"]], isLeaderSequence: true)
    )
    expectEqual(
      display(
        for: ActionRequest(id: "workspace_tab.create"),
        in: try shortcutMap(bindingEntries: entries, leader: "cmd-space")),
      ShortcutDisplay(strokes: [["⌘", "Space"], ["w"], ["n"]], isLeaderSequence: true)
    )
  }

  @Test
  func displayPrefersChordOverLeaderSequence() throws {
    let map = try shortcutMap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace, sequence: LeaderSequence(keys: ["p"]),
            value: .action("command_palette.open", payload: [:]))),
        .regular(
          KeymapBinding(
            context: .workspace, shortcut: Shortcut("cmd-p"),
            value: .action("command_palette.open", payload: [:]))),
      ], leader: "ctrl-.")

    expectEqual(
      display(for: ActionRequest(id: "command_palette.open"), in: map),
      ShortcutDisplay(strokes: [["⌘", "p"]])
    )
  }

  @Test
  func displayMatchesRequestPayloadAndKeepsArrowSymbols() throws {
    let map = try shortcutMap(bindingEntries: [
      .regular(
        KeymapBinding(
          context: .workspace, shortcut: Shortcut("ctrl-option-left"),
          value: .action("workspace_tab.goto", payload: ["index": .number(1)])))
    ])

    expectEqual(
      display(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)]), in: map),
      ShortcutDisplay(strokes: [["⌃", "⌥", "←"]])
    )
    expectEqual(
      display(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)]), in: map),
      nil
    )
    expectEqual(display(for: ActionRequest(id: "workspace_tab.goto"), in: map), nil)
  }

  @Test
  func deletionAndEscapeKeysDrawAsSymbols() {
    expectEqual(ShortcutDisplayLabel.keys(for: Shortcut("cmd-backspace")), ["⌘", "⌫"])
    expectEqual(ShortcutDisplayLabel.keys(for: Shortcut("option-delete")), ["⌥", "⌦"])
    expectEqual(ShortcutDisplayLabel.keys(for: Shortcut("escape")), ["Esc"])
    expectEqual(ShortcutDisplayLabel.keys(for: Shortcut("ctrl-tab")), ["⌃", "Tab"])
  }

  private func display(for request: ActionRequest, in map: EffectiveShortcutMap) -> ShortcutDisplay? {
    map.primaryBinding(for: request).map {
      ShortcutDisplay(binding: $0, leader: map.configuredLeader)
    }
  }

  private func shortcutMap(
    bindingEntries: [KeymapBindingEntry], leader: String = "space"
  ) throws -> EffectiveShortcutMap {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: bindingEntries),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut(leader)),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    return result.map
  }
}
