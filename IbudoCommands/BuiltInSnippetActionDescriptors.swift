import Foundation
import IbudoCore

extension BuiltInActions {
  private static let snippetIDPayloadSchema = ActionPayloadSchema(fields: [
    "snippet_id": ActionPayloadField(.string)
  ])

  private static let snippetDraftPayloadSchema = ActionPayloadSchema(fields: [
    "title": ActionPayloadField(.string),
    "body": ActionPayloadField(.string),
  ])

  private static let snippetUpdatePayloadSchema = ActionPayloadSchema(fields: [
    "snippet_id": ActionPayloadField(.string),
    "title": ActionPayloadField(.string),
    "body": ActionPayloadField(.string),
  ])

  static func snippetDescriptors(actions: SnippetActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "snippet.paste",
        title: "Paste Snippet",
        category: .snippets,
        context: .workspace,
        payloadSchema: snippetIDPayloadSchema,
        availability: actions.pasteAvailability,
        asyncHandler: actions.asyncHandler,
        handler: actions.paste
      ),
      descriptor(
        id: "snippet.copy",
        title: "Copy Snippet",
        category: .snippets,
        context: .workspace,
        payloadSchema: snippetIDPayloadSchema,
        availability: actions.copyAvailability,
        asyncHandler: actions.asyncHandler,
        handler: actions.copy
      ),
      descriptor(
        id: "snippet.create",
        title: "Create Snippet",
        category: .snippets,
        context: .snippetsPanel,
        payloadSchema: snippetDraftPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.createAvailability,
        asyncHandler: actions.asyncHandler,
        handler: actions.create
      ),
      descriptor(
        id: "snippets.open_create_modal",
        title: "Create Snippet",
        category: .snippets,
        context: .workspaceTab,
        availability: actions.openCreateModalAvailability,
        handler: actions.openCreateModal
      ),
      descriptor(
        id: "snippet.edit",
        title: "Edit Snippet",
        category: .snippets,
        context: .workspace,
        payloadSchema: snippetIDPayloadSchema,
        availability: actions.editAvailability,
        asyncHandler: actions.asyncHandler,
        handler: actions.edit
      ),
      descriptor(
        id: "snippet.update",
        title: "Update Snippet",
        category: .snippets,
        context: .snippetsPanel,
        payloadSchema: snippetUpdatePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.updateAvailability,
        asyncHandler: actions.asyncHandler,
        handler: actions.update
      ),
      descriptor(
        id: "snippet.delete",
        title: "Delete Snippet",
        category: .snippets,
        context: .snippetsPanel,
        payloadSchema: snippetIDPayloadSchema,
        sideEffects: [.mutatesSession],
        requiresConfirmation: true,
        confirmationPrompt: ActionConfirmationPrompt(
          id: SnippetActionHandlers.deleteConfirmationID,
          title: "Delete Snippet",
          message: "Delete this snippet?",
          destructive: true
        ),
        availability: actions.deleteAvailability,
        asyncHandler: actions.asyncHandler,
        handler: actions.delete
      ),
    ]
  }
}
