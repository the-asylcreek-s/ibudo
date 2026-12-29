import Foundation
import IbudoCore

extension BuiltInActions {
  private static let workspaceCreatePayloadSchema = ActionPayloadSchema(fields: [
    "name": ActionPayloadField(.string, required: false)
  ])

  private static let workspaceSelectionPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_id": ActionPayloadField(.string),
    "server": ActionPayloadField(.string, required: false),
  ])

  /// Without a workspace ID the action is about the workspace being shown.
  private static let optionalWorkspacePayloadSchema = ActionPayloadSchema(fields: [
    "workspace_id": ActionPayloadField(.string, required: false),
    "server": ActionPayloadField(.string, required: false),
  ])

  private static let workspaceRenamePayloadSchema = ActionPayloadSchema(fields: [
    "name": ActionPayloadField(.string),
    "workspace_id": ActionPayloadField(.string),
    "server": ActionPayloadField(.string, required: false),
  ])

  private static let paneRevealPayloadSchema = ActionPayloadSchema(fields: [
    "pane_id": ActionPayloadField(.string),
    "server": ActionPayloadField(.string),
  ])

  static func workspaceActionDescriptors(
    actions: WorkspaceActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace.create",
        title: "New Workspace",
        keywords: ["create"],
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceCreatePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.createAvailability,
        asyncHandler: actions.createAsync,
        handler: actions.create
      ),
      descriptor(
        id: "workspace.select",
        title: "Select Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceSelectionPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.selectAvailability,
        handler: actions.select
      ),
      descriptor(
        id: "workspace.rename",
        title: "Rename Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceRenamePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.renameAvailability,
        asyncHandler: actions.renameAsync,
        handler: actions.rename
      ),
      descriptor(
        id: "workspace.open_rename_modal",
        title: "Rename Workspace…",
        category: .workspace,
        context: .workspace,
        payloadSchema: optionalWorkspacePayloadSchema,
        availability: actions.openRenameModalAvailability,
        handler: actions.openRenameModal
      ),
      descriptor(
        id: "workspace.delete",
        title: "Delete Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceSelectionPayloadSchema,
        sideEffects: [.mutatesSession],
        requiresConfirmation: false,
        availability: actions.deleteAvailability,
        asyncHandler: actions.deleteAsync,
        handler: actions.delete
      ),
      descriptor(
        id: "workspace.next",
        title: "Next Workspace",
        category: .workspace,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.nextAvailability,
        handler: actions.next
      ),
      descriptor(
        id: "workspace.previous",
        title: "Previous Workspace",
        category: .workspace,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.previousAvailability,
        handler: actions.previous
      ),
      descriptor(
        id: "pane.reveal",
        title: "Go to Pane",
        category: .pane,
        context: .workspace,
        payloadSchema: paneRevealPayloadSchema,
        availability: actions.revealPaneAvailability,
        handler: actions.revealPane
      ),
      descriptor(
        id: "pane.reveal_next_attention",
        title: "Go to Next Pane That Needs You",
        category: .pane,
        context: .workspace,
        availability: actions.revealNextAttentionAvailability,
        handler: actions.revealNextAttention
      ),
      descriptor(
        id: "workspace_tab.focus_sidebar",
        title: "Focus Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        availability: actions.focusSidebarAvailability,
        handler: actions.focusSidebar
      ),
    ]
  }
}
