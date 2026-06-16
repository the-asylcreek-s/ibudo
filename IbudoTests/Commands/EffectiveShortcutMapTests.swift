import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoCommands

final class EffectiveShortcutMapTests: XCTestCase {
  func testDefaultKeymapValidatesAgainstBuiltInsAndResolvesCommandPalette() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    XCTAssertEqual(result.diagnostics, [])
    XCTAssertEqual(
      result.map.binding(for: Shortcut("cmd-p"), in: .workspace),
      ResolvedShortcut(
        context: .workspace,
        shortcut: Shortcut("cmd-p"),
        actionID: "command_palette.open",
        payload: [:]
      )
    )
    XCTAssertEqual(
      result.map.binding(for: Shortcut("cmd-p"), in: .workspace)?.request,
      ActionRequest(id: "command_palette.open")
    )
  }

  func testDefaultKeymapResolvesNewWorkspaceTabShortcut() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    XCTAssertEqual(result.diagnostics, [])
    XCTAssertEqual(result.conflictDiagnostics, [])
    XCTAssertEqual(
      result.map.binding(for: Shortcut("cmd-t"), in: .workspace),
      ResolvedShortcut(
        context: .workspace,
        shortcut: Shortcut("cmd-t"),
        actionID: "workspace_tab.create",
        payload: [:]
      )
    )
  }

  func testUnknownActionRejectsBinding() throws {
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

    XCTAssertNil(result.map.binding(for: shortcut, in: .workspace))
    XCTAssertEqual(
      result.diagnostics,
      [.unknownActionID(actionID: "missing.action", context: .workspace, shortcut: shortcut)]
    )
  }

  func testInvalidPayloadRejectsBindingAndUsesCanonicalActionID() throws {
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

    XCTAssertNil(result.map.binding(for: shortcut, in: .gitPanel))
    XCTAssertEqual(
      result.diagnostics.map(\.actionID),
      [
        "git.discard_selected",
        "git.discard_selected",
      ])
    XCTAssertEqual(
      result.diagnostics.first,
      .deprecatedAlias(
        alias: "git.discard",
        canonicalID: "git.discard_selected",
        context: .gitPanel,
        shortcut: shortcut
      )
    )
  }

  func testDeprecatedAliasResolvesToCanonicalActionIDAndEmitsDiagnostic() throws {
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

    XCTAssertEqual(
      result.map.binding(for: shortcut, in: .terminalPane)?.actionID,
      "pane.split_right"
    )
    XCTAssertEqual(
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

  func testDisabledBindingDoesNotClaimShortcutOrEmitDiagnostics() throws {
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

    XCTAssertNil(result.map.binding(for: shortcut, in: .terminalPane))
    XCTAssertEqual(result.diagnostics, [])
    XCTAssertEqual(result.map.allBindings(), [])
  }

  func testFindsResolvedShortcutForActionID() throws {
    let result = EffectiveShortcutMap.build(
      keymap: .defaults,
      registry: try ActionRegistry.builtIns()
    )

    XCTAssertEqual(
      result.map.primaryShortcut(for: "pane.move_left")?.shortcut,
      Shortcut("ctrl-option-left")
    )
  }

  func testDisabledBindingRemovesActionShortcutLookup() throws {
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

    XCTAssertNil(result.map.primaryShortcut(for: "pane.move_left"))
  }

  func testActionShortcutLookupUsesLatestRemap() throws {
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

    XCTAssertEqual(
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
