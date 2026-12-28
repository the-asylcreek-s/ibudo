import Foundation
import IbudoCore

extension BuiltInActions {
  private static let composerCommentPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string), "comment_id": ActionPayloadField(.string),
  ])

  static func composerDescriptors(actions: ComposerActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "composer.set_draft", title: "Set Composer Draft", category: .composer,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "workspace_tab_id": .init(.string, required: false),
          "text": .init(.string),
        ]),
        sideEffects: [.mutatesSession], availability: actions.toggleAvailability,
        handler: actions.setDraft
      ),
      descriptor(
        id: "composer.toggle",
        title: "Toggle Composer",
        category: .composer,
        context: .workspaceTab,
        availability: actions.toggleAvailability,
        handler: actions.toggle
      ),
      descriptor(
        id: "composer.expand",
        title: "Expand Composer",
        category: .composer,
        context: .composer,
        availability: actions.expandAvailability,
        handler: actions.expand
      ),
      descriptor(
        id: "composer.compact",
        title: "Compact Composer",
        category: .composer,
        context: .composer,
        availability: actions.compactAvailability,
        handler: actions.compact
      ),
      descriptor(
        id: "composer.send",
        title: "Send Composer Contents to Terminal Pane",
        category: .composer,
        context: .workspaceTab,
        sideEffects: [.mutatesExternalState],
        availability: actions.sendAvailability,
        asyncHandler: actions.sendAsync,
        handler: actions.send
      ),
      descriptor(
        id: "composer.copy",
        title: "Copy Composer",
        category: .composer,
        context: .workspaceTab,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.copyAvailability,
        handler: actions.copy
      ),
      descriptor(
        id: "composer.clear",
        title: "Clear Composer",
        category: .composer,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        recordsActivity: true,
        availability: actions.clearAvailability,
        handler: actions.clear
      ),
      descriptor(
        id: "composer.comment.open", title: "Open Source", category: .composer,
        context: .workspaceTab, payloadSchema: composerCommentPayloadSchema,
        recordsActivity: true, availability: actions.comments.openAvailability,
        asyncHandler: actions.comments.openAsync, handler: actions.comments.open),
      descriptor(
        id: "composer.comment.delete", title: "Delete Comment", category: .composer,
        context: .workspaceTab, payloadSchema: composerCommentPayloadSchema,
        sideEffects: [.mutatesSession], recordsActivity: true,
        availability: actions.comments.deleteAvailability, handler: actions.comments.delete),
    ]
  }
}
