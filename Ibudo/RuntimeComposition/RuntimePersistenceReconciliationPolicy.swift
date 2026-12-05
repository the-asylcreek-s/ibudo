import IbudoCore

enum RuntimePersistenceReconciliationPolicy {
  private static let actionIDs: Set<ActionID> = [
    "terminal.new_pane",
    "pane.rename", "pane.clear_title",
    "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down",
    "pane.focus_in_slot", "pane.close", "pane.move_to_tab", "pane.split_down", "pane.split_right",
    "pane.swap", "pane.move_focus", "pane.goto", "pane.go_back", "pane.go_forward", "pane.go_up",
    "pane.go_down", "pane.go_left", "pane.go_right", "pane.toggle_maximize", "pane.unmaximize",
    "pane.arrange_grid", "pane.arrange_horizontal", "pane.arrange_vertical", "pane.arrange_evenly",
    "pane.balance", "file_tree.open_preview", "file_preview.open", "file_preview.open_remote_sibling",
    "file_preview.refresh",
    "workspace.create", "workspace.select", "workspace.delete", "workspace.next",
    "workspace.previous",
    "workspace_tab.create", "workspace_tab.select", "workspace_tab.close",
    "workspace_tab.toggle_files_sidebar", "workspace_tab.toggle_snippets_sidebar",
    "workspace_tab.toggle_git_sidebar", "workspace_tab.toggle_ssh_sidebar",
    "workspace_tab.toggle_activity_sidebar", "workspace_tab.show_activity_sidebar",
    "workspace_tab.toggle_ports_sidebar", "workspace_tab.goto",
  ]

  static func contains(_ actionID: ActionID) -> Bool {
    actionIDs.contains(actionID)
  }
}
