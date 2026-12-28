import Foundation
import IbudoCore

extension BuiltInActions {
  private static let workspaceTabIDPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string)
  ])
  /// Without a tab ID the action is about the current tab.
  private static let optionalWorkspaceTabIDPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false)
  ])

  static func workspaceTabDescriptors(
    actions: WorkspaceTabActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace_tab.create",
        title: "New Tab",
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: { _, _ in .available },
        asyncHandler: actions.createAsync,
        handler: actions.create
      ),
      descriptor(
        id: "workspace_tab.select",
        title: "Select Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabIDPayloadSchema,
        availability: { _, _ in .available },
        handler: actions.select
      ),
      descriptor(
        id: "workspace_tab.rename",
        title: "Rename Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "title": ActionPayloadField(.string),
          "workspace_tab_id": ActionPayloadField(.string),
        ]),
        sideEffects: [.mutatesSession],
        availability: { _, _ in .available },
        asyncHandler: actions.renameAsync,
        handler: actions.rename
      ),
      descriptor(
        id: "workspace_tab.open_rename_modal",
        title: "Rename Tab…",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: optionalWorkspaceTabIDPayloadSchema,
        availability: { _, _ in .available },
        handler: actions.openRenameModal
      ),
      descriptor(
        id: "workspace_tab.clear_title",
        title: "Clear Tab Title",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: optionalWorkspaceTabIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: { _, _ in .available },
        asyncHandler: actions.clearTitleAsync,
        handler: actions.clearTitle
      ),
      descriptor(
        id: "workspace_tab.reorder",
        title: "Reorder Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "workspace_tab_id": ActionPayloadField(.string),
          "before_workspace_tab_id": ActionPayloadField(.string, required: false),
        ]),
        sideEffects: [.mutatesSession],
        availability: actions.reorderAvailability,
        asyncHandler: actions.reorderAsync,
        handler: actions.reorder
      ),
      descriptor(
        id: "workspace_tab.move_left",
        title: "Move Tab Left",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: optionalWorkspaceTabIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveAvailability,
        asyncHandler: actions.moveAsync,
        handler: actions.move
      ),
      descriptor(
        id: "workspace_tab.move_right",
        title: "Move Tab Right",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: optionalWorkspaceTabIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveAvailability,
        asyncHandler: actions.moveAsync,
        handler: actions.move
      ),
      descriptor(
        id: "workspace_tab.close",
        title: "Close Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: optionalWorkspaceTabIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.closeAvailability,
        asyncHandler: actions.closeAsync,
        handler: actions.close
      ),
      descriptor(
        id: "workspace_tab.toggle_snippets_sidebar",
        title: "Toggle Snippets Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleSnippetsSidebarAvailability,
        handler: actions.toggleSnippetsSidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_files_sidebar",
        title: "Toggle Files Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleFilesSidebarAvailability,
        handler: actions.toggleFilesSidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_git_sidebar",
        title: "Toggle Git Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleGitSidebarAvailability,
        handler: actions.toggleGitSidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_activity_sidebar",
        title: "Toggle Activity Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.activitySidebarAvailability,
        handler: actions.toggleActivitySidebar
      ),
      descriptor(
        id: "workspace_tab.show_activity_sidebar",
        title: "Show Activity Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.activitySidebarAvailability,
        handler: actions.showActivitySidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_ssh_sidebar",
        title: "Toggle SSH Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleSSHSidebarAvailability,
        handler: actions.toggleSSHSidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_ports_sidebar",
        title: "Toggle Ports Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.togglePortsSidebarAvailability,
        handler: actions.togglePortsSidebar
      ),
    ]
  }
}
