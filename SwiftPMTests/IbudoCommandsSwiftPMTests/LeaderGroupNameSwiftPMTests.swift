import IbudoCommands
import IbudoCore
import Testing

struct LeaderGroupNameSwiftPMTests {
  @Test
  func groupNameFallsBackFromSharedTitleWordsToCategoryToCount() throws {
    let registry = try ActionRegistry.builtIns()
    func name(_ ids: [ActionID]) -> String {
      LeaderGroupName.derived(from: ids.compactMap(registry.descriptor(for:)))
    }

    // "Move Pane to Left Split" + "Move Pane to Right Split", trailing "to" dropped.
    #expect(name(["pane.move_left", "pane.move_right"]) == "Move Pane")
    #expect(name(["snippets.open_create_modal"]) == "Snippets")
    #expect(name(["terminal.clear", "workspace_tab.create"]) == "2 actions")
  }
}
