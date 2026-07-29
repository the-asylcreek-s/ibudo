import Foundation
import IbudoCore

extension BuiltInActions {
  static func gitDescriptors(actions: GitActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "git.open_changes",
        title: "Open Changes Pane",
        category: .git,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "path": ActionPayloadField(.string, required: false)
        ]),
        sideEffects: [.mutatesSession],
        availability: actions.openChangesAvailability,
        handler: { request, context, _ in actions.openChanges(request, context) }
      ),
      descriptor(
        id: "git.refresh",
        title: "Refresh Git",
        category: .git,
        context: .gitPanel,
        recordsActivity: true,
        availability: actions.refreshAvailability,
        handler: { request, context, _ in actions.refresh(request, context) }
      ),
      descriptor(
        id: "git.stage_file",
        title: "Stage File",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: ["path": ActionPayloadField(.string)]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.stageFileAvailability,
        handler: { request, context, _ in actions.stageFile(request, context) }
      ),
      descriptor(
        id: "git.stage_all",
        title: "Stage All",
        category: .git,
        context: .gitPanel,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.stageAllAvailability,
        handler: { request, context, _ in actions.stageAll(request, context) }
      ),
      descriptor(
        id: "git.stage_folder",
        title: "Stage Folder",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: [
          "path": ActionPayloadField(.string),
          "section": ActionPayloadField(.string),
        ]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.stageFolderAvailability,
        handler: { request, context, _ in actions.stageFolder(request, context) }
      ),
      descriptor(
        id: "git.unstage_file",
        title: "Unstage File",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: ["path": ActionPayloadField(.string)]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.unstageFileAvailability,
        handler: { request, context, _ in actions.unstageFile(request, context) }
      ),
      descriptor(
        id: "git.unstage_all",
        title: "Unstage All",
        category: .git,
        context: .gitPanel,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.unstageAllAvailability,
        handler: { request, context, _ in actions.unstageAll(request, context) }
      ),
      descriptor(
        id: "git.unstage_folder",
        title: "Unstage Folder",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: [
          "path": ActionPayloadField(.string),
          "section": ActionPayloadField(.string),
        ]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.unstageFolderAvailability,
        handler: { request, context, _ in actions.unstageFolder(request, context) }
      ),
      descriptor(
        id: "git.commit",
        title: "Commit",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: [
          "message": ActionPayloadField(.string, required: false)
        ]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.commitAvailability,
        handler: { request, context, _ in actions.commit(request, context) }
      ),
      descriptor(
        id: "git.open_commit_diff",
        title: "Open Commit Diff",
        category: .git,
        context: .gitPanel,
        payloadSchema: nativeTargetSchema,
        sideEffects: [.mutatesSession],
        recordsActivity: true,
        availability: actions.nativeHistoryAvailability,
        asyncHandler: actions.openCommitDiff
      ),
      descriptor(
        id: "git.open_stash_diff",
        title: "Open Stash Diff",
        category: .git,
        context: .gitPanel,
        payloadSchema: nativeTargetSchema,
        sideEffects: [.mutatesSession],
        recordsActivity: true,
        availability: actions.nativeHistoryAvailability,
        asyncHandler: actions.openStashDiff
      ),
      descriptor(
        id: "git.create_stash",
        title: "Create Stash",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: [
          "target": ActionPayloadField(.string),
          "message": ActionPayloadField(.string, required: false),
        ]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.createStashAvailability,
        asyncHandler: actions.createStash
      ),
      stashDescriptor(
        id: "git.apply_stash",
        title: "Apply Stash",
        actions: actions
      ),
      stashDescriptor(
        id: "git.pop_stash",
        title: "Pop Stash",
        actions: actions
      ),
      stashDescriptor(
        id: "git.drop_stash",
        title: "Drop Stash",
        actions: actions
      ),
      descriptor(
        id: "git.discard_selected",
        title: "Discard Selected Changes",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: ["target": ActionPayloadField(.string)]),
        sideEffects: [.mutatesExternalState],
        requiresConfirmation: true,
        confirmationPrompt: ActionConfirmationPrompt(
          title: "Discard Changes",
          message: "Discard selected changes?",
          destructive: true
        ),
        recordsActivity: true,
        availability: gitDiscardAvailability
      ),
    ]
  }

  private static let nativeTargetSchema = ActionPayloadSchema(fields: [
    "target_id": ActionPayloadField(.string)
  ])

  private static func stashDescriptor(
    id: ActionID,
    title: String,
    actions: GitActionHandlers
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      category: .git,
      context: .gitPanel,
      payloadSchema: nativeTargetSchema,
      sideEffects: [.mutatesExternalState],
      recordsActivity: true,
      availability: actions.stashMutationAvailability,
      asyncHandler: actions.stashAction
    )
  }

  private static let gitDiscardAvailability: ActionAvailabilityEvaluator = { _, _ in
    return .unavailable(
      ActionUnavailable(
        reason: "Discarding Git changes is outside the current Git sidebar contract.",
        diagnosticCode: "git_discard_unavailable"
      ))
  }
}
