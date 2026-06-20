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
