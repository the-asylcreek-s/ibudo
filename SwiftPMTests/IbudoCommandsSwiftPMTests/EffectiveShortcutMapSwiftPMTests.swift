import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct EffectiveShortcutMapSwiftPMTests {
  @Test
  func defaultKeymapValidatesAgainstBuiltInsAndResolvesCommandPalette() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(
      result.map.binding(for: Shortcut("cmd-p"), in: .workspace),
      ResolvedShortcut(
        context: .workspace,
        shortcut: Shortcut("cmd-p"),
        actionID: "command_palette.open",
        payload: [:]
      )
    )
    expectEqual(
      result.map.binding(for: Shortcut("cmd-p"), in: .workspace)?.request,
      ActionRequest(id: "command_palette.open")
    )
  }

  @Test
  func defaultKeymapResolvesTheFindLeaderSequences() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    for (key, actionID) in [
      ("f", "palette.scope.files"), ("c", "palette.scope.commands"), ("b", "palette.scope.branches"),
      ("r", "palette.scope.pull_requests"), ("s", "palette.scope.stash"),
      ("l", "palette.scope.history"), ("o", "palette.scope.remotes"),
      ("n", "palette.scope.snippets"), ("h", "palette.scope.ssh"), ("t", "palette.scope.tmux"),
      ("w", "palette.scope.workspaces"), ("m", "palette.scope.comments"),
    ] {
      expectEqual(
        result.map.leaderBinding(for: LeaderSequence(keys: ["f", key]), in: .workspace)?.actionID,
        ActionID(actionID))
    }
  }

  @Test
  func defaultKeymapResolvesNewWorkspaceTabShortcut() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    expectEqual(
      result.map.binding(for: Shortcut("cmd-t"), in: .workspace),
      ResolvedShortcut(
        context: .workspace,
        shortcut: Shortcut("cmd-t"),
        actionID: "workspace_tab.create",
        payload: [:]
      )
    )
  }

  @Test
  func defaultKeymapResolvesWorkspaceTabGotoShortcuts() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])

    let expectedIndexes: [(String, Double)] = [
      ("cmd-1", 1),
      ("cmd-2", 2),
      ("cmd-3", 3),
      ("cmd-4", 4),
      ("cmd-5", 5),
      ("cmd-6", 6),
      ("cmd-7", 7),
      ("cmd-8", 8),
      ("cmd-9", 9),
      ("cmd-0", 0),
    ]

    for expected in expectedIndexes {
      let shortcut = Shortcut(expected.0)
      expectEqual(
        result.map.binding(for: shortcut, in: .workspace),
        ResolvedShortcut(
          context: .workspace,
          shortcut: shortcut,
          actionID: "workspace_tab.goto",
          payload: ["index": .number(expected.1)]
        ),
        expected.0
      )
    }
  }

  @Test
  func defaultKeymapResolvesPaneFocusInSlotShortcutsFromWorkspaceTab() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])

    for index in 1...9 {
      let shortcut = Shortcut("ctrl-\(index)")
      expectEqual(
        result.map.binding(for: shortcut, in: .workspaceTab),
        ResolvedShortcut(
          context: .workspaceTab,
          shortcut: shortcut,
          actionID: "pane.focus_in_slot",
          payload: ["index": .number(Double(index))]
        ),
        "ctrl-\(index)"
      )
    }

    expectNil(result.map.binding(for: Shortcut("ctrl-0"), in: .workspaceTab))
    expectEqual(
      result.map.binding(for: Shortcut("cmd-1"), in: .workspace)?.request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
    )
    expectEqual(
      result.map.binding(for: Shortcut("cmd-0"), in: .workspace)?.request,
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)])
    )
  }

  @Test
  func defaultKeymapResolvesGitCommitShortcutThroughDraftBackedAction() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    expectEqual(
      result.map.binding(for: Shortcut("cmd-return"), in: .gitPanel),
      ResolvedShortcut(
        context: .gitPanel,
        shortcut: Shortcut("cmd-return"),
        actionID: "git.commit",
        payload: [:]
      )
    )
    expectEqual(
      result.map.binding(for: Shortcut("cmd-return"), in: .gitPanel)?.request,
      ActionRequest(id: "git.commit")
    )
  }

  @Test
  func paneContextsInheritPaneFocusInSlotFromWorkspaceTab() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    let inheritedContexts: [[KeymapContext]] = [
      [.terminalPane, .workspaceTab, .workspace],
      [.sshPane, .terminalPane, .workspaceTab, .workspace],
      [.browserPane, .workspaceTab, .workspace],
      [.filePreviewPane, .workspaceTab, .workspace],
      [.diffPane, .workspaceTab, .workspace],
    ]

    for contexts in inheritedContexts {
      for index in 1...9 {
        let shortcut = Shortcut("ctrl-\(index)")
        expectEqual(
          result.map.binding(for: shortcut, in: contexts),
          ResolvedShortcut(
            context: .workspaceTab,
            shortcut: shortcut,
            actionID: "pane.focus_in_slot",
            payload: ["index": .number(Double(index))]
          ),
          "\(shortcut.normalized) \(contexts)"
        )
      }
    }
  }

  @Test
  func paneSpecificBindingConflictsWithWorkspaceTabPaneFocusInSlotShortcut() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(
        bindings: IbudoKeymap.defaults.bindings + [
          KeymapBinding(
            context: .terminalPane,
            shortcut: Shortcut("ctrl-1"),
            value: .action("terminal.clear", payload: [:])
          )
        ]),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(
      result.conflictDiagnostics,
      [
        .conflict(
          shortcut: Shortcut("ctrl-1"),
          leftContext: .workspaceTab,
          rightContext: .terminalPane,
          leftActionID: "pane.focus_in_slot",
          rightActionID: "terminal.clear"
        )
      ]
    )
    expectNil(result.map.binding(for: Shortcut("ctrl-1"), in: .workspaceTab))
    expectNil(result.map.binding(for: Shortcut("ctrl-1"), in: .terminalPane))
  }

  @Test
  func nonPaneContextBindingConflictsWithWorkspaceTabPaneFocusInSlotShortcut() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(
        bindings: IbudoKeymap.defaults.bindings + [
          KeymapBinding(
            context: .gitPanel,
            shortcut: Shortcut("ctrl-1"),
            value: .action("git.commit", payload: [:])
          )
        ]),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.diagnostics, [])
    expectEqual(
      result.conflictDiagnostics,
      [
        .conflict(
          shortcut: Shortcut("ctrl-1"),
          leftContext: .workspaceTab,
          rightContext: .gitPanel,
          leftActionID: "pane.focus_in_slot",
          rightActionID: "git.commit"
        )
      ]
    )
    expectNil(result.map.binding(for: Shortcut("ctrl-1"), in: .workspaceTab))
    expectNil(result.map.binding(for: Shortcut("ctrl-1"), in: .gitPanel))
  }

  @Test
  func unknownActionRejectsBinding() throws {
    let shortcut = Shortcut("cmd-x")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: shortcut,
          value: .action("missing.action", payload: [:])
        )
      ]),
      registry: try ActionRegistry(descriptors: [Self.descriptor(id: "known.action")])
    )

    expectNil(result.map.binding(for: shortcut, in: .workspace))
    expectEqual(
      result.diagnostics,
      [.unknownActionID(actionID: "missing.action", context: .workspace, shortcut: shortcut)]
    )
  }

  @Test
  func resetSessionRestoreBindingIsRejectedForShortcutRouting() throws {
    let shortcut = Shortcut("cmd-shift-r")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: shortcut,
          value: .action("diagnostics.reset_session_restore", payload: [:])
        )
      ]),
      registry: try ActionRegistry.builtIns()
    )

    expectNil(result.map.binding(for: shortcut, in: .workspace))
    expectNil(result.map.primaryShortcut(for: "diagnostics.reset_session_restore"))
    expectFalse(
      result.map.allBindings().contains { $0.actionID == "diagnostics.reset_session_restore" })
    expectEqual(
      result.diagnostics,
      [
        .ineligibleActionID(
          actionID: "diagnostics.reset_session_restore",
          context: .workspace,
          shortcut: shortcut
        )
      ]
    )
  }

  @Test
  func invalidPayloadRejectsBindingAndUsesCanonicalActionID() throws {
    let shortcut = Shortcut("backspace")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .gitPanel,
          shortcut: shortcut,
          value: .action("git.discard", payload: ["target": .bool(false)])
        )
      ]),
      registry: try ActionRegistry(
        descriptors: [
          Self.descriptor(
            id: "git.discard_selected",
            payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)])
          )
        ],
        deprecatedAliases: ["git.discard": "git.discard_selected"]
      )
    )

    expectNil(result.map.binding(for: shortcut, in: .gitPanel))
    expectEqual(
      result.diagnostics.map(\.actionID),
      [
        "git.discard_selected",
        "git.discard_selected",
      ])
    expectEqual(
      result.diagnostics.first,
      .deprecatedAlias(
        alias: "git.discard",
        canonicalID: "git.discard_selected",
        context: .gitPanel,
        shortcut: shortcut
      )
    )
  }

  @Test
  func deprecatedAliasResolvesToCanonicalActionIDAndEmitsDiagnostic() throws {
    let shortcut = Shortcut("cmd-d")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: shortcut,
          value: .action("pane.split_vertical", payload: [:])
        )
      ]),
      registry: try ActionRegistry(
        descriptors: [Self.descriptor(id: "pane.split_right")],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      )
    )

    expectEqual(
      result.map.binding(for: shortcut, in: .terminalPane)?.actionID,
      "pane.split_right"
    )
    expectEqual(
      result.diagnostics,
      [
        .deprecatedAlias(
          alias: "pane.split_vertical",
          canonicalID: "pane.split_right",
          context: .terminalPane,
          shortcut: shortcut
        )
      ]
    )
  }

  @Test
  func disabledBindingDoesNotClaimShortcutOrEmitDiagnostics() throws {
    let shortcut = Shortcut("cmd-d")
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: shortcut,
          value: .disabled
        )
      ]),
      registry: try ActionRegistry(descriptors: [Self.descriptor(id: "pane.split_right")])
    )

    expectNil(result.map.binding(for: shortcut, in: .terminalPane))
    expectEqual(result.diagnostics, [])
    expectEqual(result.map.allBindings(), [])
  }

  @Test
  func findsResolvedShortcutForActionID() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(
      result.map.primaryShortcut(for: "pane.move_left")?.shortcut,
      Shortcut("ctrl-option-left")
    )
  }

  @Test
  func actionRequestShortcutLookupMatchesPayload() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-1"),
          value: .action("workspace_tab.goto", payload: ["index": .number(1)])
        ),
        KeymapBinding(
          context: .workspace,
          shortcut: Shortcut("cmd-0"),
          value: .action("workspace_tab.goto", payload: ["index": .number(0)])
        ),
      ]),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(
      result.map.primaryShortcut(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
      )?.shortcut,
      Shortcut("cmd-1")
    )
    expectEqual(
      result.map.primaryShortcut(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)])
      )?.shortcut,
      Shortcut("cmd-0")
    )
    expectNil(
      result.map.primaryShortcut(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
      )
    )
  }

  @Test
  func disabledBindingRemovesActionShortcutLookup() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("ctrl-option-left"),
          value: .disabled
        )
      ]),
      registry: try ActionRegistry.builtIns()
    )

    expectNil(result.map.primaryShortcut(for: "pane.move_left"))
  }

  @Test
  func actionShortcutLookupUsesLatestRemap() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("ctrl-option-left"),
          value: .disabled
        ),
        KeymapBinding(
          context: .terminalPane,
          shortcut: Shortcut("cmd-shift-left"),
          value: .action("pane.move_left", payload: [:])
        ),
      ]),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(
      result.map.primaryShortcut(for: "pane.move_left")?.shortcut,
      Shortcut("cmd-shift-left")
    )
  }

  @Test
  func leaderBindingsValidateAndResolveCanonicalActions() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w"]),
            value: .action("pane.split_vertical", payload: [:])
          ))
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: try ActionRegistry(
        descriptors: [Self.descriptor(id: "pane.split_right")],
        deprecatedAliases: ["pane.split_vertical": "pane.split_right"]
      )
    )

    expectEqual(
      result.map.leaderBinding(for: LeaderSequence(keys: ["w"]), in: .workspace)?.actionID,
      "pane.split_right"
    )
    expectEqual(
      result.diagnostics,
      [
        .deprecatedLeaderAlias(
          alias: "pane.split_vertical",
          canonicalID: "pane.split_right",
          context: .workspace,
          sequence: LeaderSequence(keys: ["w"])
        )
      ]
    )
  }

  @Test
  func invalidLeaderBindingsDoNotBecomeActive() throws {
    let invalidPayloadSequence = LeaderSequence(keys: ["g"])
    let unknownSequence = LeaderSequence(keys: ["x"])
    let ineligibleSequence = LeaderSequence(keys: ["r"])
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: invalidPayloadSequence,
            value: .action("workspace_tab.goto", payload: ["index": .string("one")])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: unknownSequence,
            value: .action("missing.action", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: ineligibleSequence,
            value: .action("diagnostics.reset_session_restore", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: try ActionRegistry.builtIns()
    )

    expectNil(result.map.leaderBinding(for: invalidPayloadSequence, in: .workspace))
    expectNil(result.map.leaderBinding(for: unknownSequence, in: .workspace))
    expectNil(result.map.leaderBinding(for: ineligibleSequence, in: .workspace))
    expectEqual(
      result.diagnostics,
      [
        .invalidLeaderPayload(
          actionID: "workspace_tab.goto",
          context: .workspace,
          sequence: invalidPayloadSequence,
          failure: .wrongPayloadType(
            actionID: "workspace_tab.goto",
            key: "index",
            expected: .number
          )
        ),
        .unknownLeaderActionID(
          actionID: "missing.action",
          context: .workspace,
          sequence: unknownSequence
        ),
        .ineligibleLeaderActionID(
          actionID: "diagnostics.reset_session_restore",
          context: .workspace,
          sequence: ineligibleSequence
        ),
      ])
  }

  @Test
  func disabledTerminalLeaderBindingsBlockWorkspaceFallback() throws {
    let sequence = LeaderSequence(keys: ["p"])
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: sequence,
            value: .action("command_palette.open", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .terminalPane,
            sequence: sequence,
            value: .disabled
          )),
        .leader(
          LeaderKeymapBinding(
            context: .sshPane,
            sequence: sequence,
            value: .disabled
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: try ActionRegistry.builtIns()
    )

    expectNil(result.map.leaderBinding(for: sequence, in: [.terminalPane, .workspace]))
    expectNil(result.map.leaderBinding(for: sequence, in: [.sshPane, .terminalPane, .workspace]))
    expectEqual(
      result.map.leaderBinding(for: sequence, in: .workspace)?.request,
      ActionRequest(id: "command_palette.open")
    )
    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
  }

  @Test
  func exactLeaderSequenceConflictsOnlyAcrossOverlappingContexts() throws {
    let sequence = LeaderSequence(keys: ["k"])
    let registry = try ActionRegistry(
      descriptors: [
        Self.descriptor(id: "terminal.clear"),
        Self.descriptor(id: "git.refresh"),
        Self.descriptor(id: "command_palette.open"),
      ])
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .terminalPane,
            sequence: sequence,
            value: .action("terminal.clear", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .gitPanel,
            sequence: sequence,
            value: .action("git.refresh", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action("command_palette.open", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .terminalPane,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action("terminal.clear", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: registry
    )

    expectEqual(
      result.map.leaderBinding(for: sequence, in: .terminalPane)?.actionID,
      "terminal.clear",
      "terminal leader route"
    )
    expectEqual(
      result.map.leaderBinding(for: sequence, in: .gitPanel)?.actionID,
      "git.refresh",
      "git panel leader route"
    )
    expectEqual(
      result.conflictDiagnostics,
      [
        .leaderConflict(
          sequence: LeaderSequence(keys: ["x"]),
          leftContext: .workspace,
          rightContext: .terminalPane,
          leftActionID: "command_palette.open",
          rightActionID: "terminal.clear"
        )
      ],
      String(describing: result.conflictDiagnostics)
    )
    expectNil(result.map.leaderBinding(for: LeaderSequence(keys: ["x"]), in: .workspace))
    expectNil(result.map.leaderBinding(for: LeaderSequence(keys: ["x"]), in: .terminalPane))
  }

  @Test
  func leaderPrefixOverlapIsValid() throws {
    let shortSequence = LeaderSequence(keys: ["w"])
    let longerSequence = LeaderSequence(keys: ["w", "c"])
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: shortSequence,
            value: .action("workspace_tab.next", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: longerSequence,
            value: .action("workspace_tab.create", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.conflictDiagnostics, [])
    expectEqual(
      result.map.leaderBinding(for: shortSequence, in: .workspace)?.actionID, "workspace_tab.next")
    expectEqual(
      result.map.leaderBinding(for: longerSequence, in: .workspace)?.actionID,
      "workspace_tab.create")
  }

  @Test
  func regularShortcutForConfiguredLeaderConflictsWithOverlappingLeaderBindings() throws {
    let leaderShortcut = Shortcut("space")
    let sequence = LeaderSequence(keys: ["w"])
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .regular(
          KeymapBinding(
            context: .workspace,
            shortcut: leaderShortcut,
            value: .action("command_palette.open", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .terminalPane,
            sequence: sequence,
            value: .action("terminal.clear", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: leaderShortcut),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(
      result.conflictDiagnostics,
      [
        .shortcutConflictWithConfiguredLeader(
          shortcut: leaderShortcut,
          regularContext: .workspace,
          leaderContext: .terminalPane,
          regularActionID: "command_palette.open",
          leaderActionID: "terminal.clear",
          leaderSequence: sequence
        )
      ]
    )
    expectNil(result.map.binding(for: leaderShortcut, in: .workspace))
    expectNil(result.map.leaderBinding(for: sequence, in: .terminalPane))
    expectNil(result.map.primaryBinding(for: "command_palette.open"))
    expectNil(result.map.primaryBinding(for: "terminal.clear"))
  }

  @Test
  func disabledTerminalLeaderOverridePreventsConfiguredLeaderConflict() throws {
    let leaderShortcut = Shortcut("space")
    let sequence = LeaderSequence(keys: ["p"])
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .regular(
          KeymapBinding(
            context: .terminalPane,
            shortcut: leaderShortcut,
            value: .action("terminal.clear", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: sequence,
            value: .action("command_palette.open", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .terminalPane,
            sequence: sequence,
            value: .disabled
          )),
        .leader(
          LeaderKeymapBinding(
            context: .sshPane,
            sequence: sequence,
            value: .disabled
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: leaderShortcut),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(result.conflictDiagnostics, [])
    expectEqual(
      result.map.binding(for: leaderShortcut, in: .terminalPane)?.request,
      ActionRequest(id: "terminal.clear")
    )
    expectNil(result.map.leaderBinding(for: sequence, in: [.terminalPane, .workspace]))
    expectNil(result.map.leaderBinding(for: sequence, in: [.sshPane, .terminalPane, .workspace]))
    expectEqual(
      result.map.leaderBinding(for: sequence, in: .workspace)?.request,
      ActionRequest(id: "command_palette.open")
    )
  }

  @Test
  func sequenceAwarePrimaryLookupPrefersRegularShortcutThenLeaderSequence() throws {
    let result = EffectiveShortcutMap.build(
      keymap: IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["p"]),
            value: .action("command_palette.open", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["1"]),
            value: .action("workspace_tab.goto", payload: ["index": .number(1)])
          )),
        .regular(
          KeymapBinding(
            context: .workspace,
            shortcut: Shortcut("cmd-p"),
            value: .action("command_palette.open", payload: [:])
          )),
      ]),
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("space")),
      registry: try ActionRegistry.builtIns()
    )

    expectEqual(
      result.map.primaryBinding(for: "command_palette.open"),
      .shortcut(
        ResolvedShortcut(
          context: .workspace,
          shortcut: Shortcut("cmd-p"),
          actionID: "command_palette.open",
          payload: [:]
        ))
    )
    expectEqual(
      result.map.primaryBinding(
        for: ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)])
      ),
      .leader(
        ResolvedLeaderShortcut(
          context: .workspace,
          sequence: LeaderSequence(keys: ["1"]),
          actionID: "workspace_tab.goto",
          payload: ["index": .number(1)]
        ))
    )
  }

  private static func descriptor(
    id: ActionID,
    payloadSchema: ActionPayloadSchema = .empty
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: "Test Action",
      category: .system,
      context: .workspace,
      payloadSchema: payloadSchema,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}
