import IbudoCore

struct DurableSessionActionPolicy {
  private let durableActionIDs: Set<ActionID> = [
    "workspace.create",
    "workspace.select",
    "workspace.rename",
    "workspace.delete",
    "workspace.next",
    "workspace.previous",
    "workspace_tab.create",
    "workspace_tab.select",
    "workspace_tab.next",
    "workspace_tab.previous",
    "workspace_tab.goto",
    "workspace_tab.close",
    "workspace_tab.reorder",
    "workspace_tab.rename",
    "workspace_tab.clear_title",
    "workspace_tab.toggle_snippets_sidebar",
    "workspace_tab.toggle_files_sidebar",
    "workspace_tab.toggle_git_sidebar",
    "workspace_tab.toggle_activity_sidebar",
    "workspace_tab.show_activity_sidebar",
    "workspace_tab.toggle_ssh_sidebar", "workspace_tab.toggle_ports_sidebar",
    "terminal.new_pane",
    "pane.split_right",
    "pane.split_down",
    "pane.close",
    "pane.rename",
    "pane.clear_title",
    "pane.focus",
    "pane.focus_in_slot",
    "pane.focus_left",
    "pane.focus_right",
    "pane.focus_up",
    "pane.focus_down",
    "pane.move_left",
    "pane.move_right",
    "pane.move_up",
    "pane.move_down",
    "pane.reorder_in_slot",
    "pane.move_to_slot",
    "pane.split_with_pane",
    "ssh.connect_profile",
    "file_preview.open",
    "file_preview.open_remote_sibling",
    "file_tree.open_preview",
  ]

  func contains(_ actionID: ActionID) -> Bool {
    durableActionIDs.contains(actionID)
  }
}
