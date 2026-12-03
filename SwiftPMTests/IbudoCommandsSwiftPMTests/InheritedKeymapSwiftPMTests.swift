import Foundation
import IbudoCore
import IbudoStorage
import Testing

@testable import IbudoCommands

struct InheritedKeymapSwiftPMTests {
  @Test
  func userBindingsInAnotherContextDoNotConflictWithInheritedDefaults() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("inherited-keymap-\(UUID().uuidString).jsonc")
    defer { try? FileManager.default.removeItem(at: url) }
    try """
    [{ "context": "WorkspaceTab", "bindings": { "cmd-w": "pane.close", "cmd-d": "pane.split_right" } }]
    """.write(to: url, atomically: true, encoding: .utf8)

    let keymap = IbudoKeymapLoader().loadKeymap(from: url).keymap
    let result = EffectiveShortcutMap.build(keymap: keymap, registry: try ActionRegistry.builtIns())

    expectEqual(result.diagnostics, [])
    expectEqual(result.conflictDiagnostics, [])
    expectEqual(
      result.map.binding(for: Shortcut("cmd-w"), in: .workspaceTab)?.actionID, ActionID("pane.close"))
    expectEqual(
      result.map.binding(for: Shortcut("cmd-p"), in: .workspace)?.actionID,
      ActionID("command_palette.open"))
  }
}
