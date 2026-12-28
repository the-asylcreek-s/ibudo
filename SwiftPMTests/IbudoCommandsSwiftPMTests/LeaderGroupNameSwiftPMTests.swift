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

    // "Move Pane to Slot on the Left" + "... on the Right", trailing "on the" dropped.
    #expect(name(["pane.move_left", "pane.move_right"]) == "Move Pane to Slot")
    #expect(name(["snippets.open_create_modal"]) == "Snippets")
    #expect(name(["pane.close", "workspace_tab.create"]) == "2 actions")
  }
}
