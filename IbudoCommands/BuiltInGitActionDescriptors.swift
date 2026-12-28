import Foundation
import IbudoCore

extension BuiltInActions {
  static func gitDescriptors(
    actions: GitActionHandlers,
    branchActions: GitBranchActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "git.open_diff_pane",
        title: "Open Diff Pane in Current Slot",
        category: .git,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "path": ActionPayloadField(.string, required: false),
        ]),
        sideEffects: [.mutatesSession],
        availability: actions.openDiffPaneAvailability,
        asyncHandler: actions.openDiffPaneAsync,
        handler: { request, context, _ in actions.openDiffPane(request, context) }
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
        id: "git.amend",
        title: "Amend Last Commit",
        category: .git,
        context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: [
          "message": ActionPayloadField(.string, required: false)
        ]),
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.commitAvailability,
        handler: { request, context, _ in actions.amend(request, context) }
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
      // The handler builds the confirmation prompt, so it can name the files at risk.
      descriptor(
        id: "git.revert_all",
        title: "Revert All",
        category: .git,
        context: .gitPanel,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.revertAllAvailability,
        asyncHandler: actions.revertAll
      ),
    ] + gitBranchDescriptors(actions: branchActions)
  }

  private static func gitBranchDescriptors(
    actions: GitBranchActionHandlers
  ) -> [ActionDescriptor] {
    [
      branchMutationDescriptor(
        id: .init(GitBranchActionID.createBranch.rawValue),
        title: "Create Branch",
        fields: ["repository_id", "name"],
        actions: actions,
        handler: actions.createBranch
      ),
      branchPresentationDescriptor(
        id: .init(GitBranchActionID.openRenameCurrentBranchModal.rawValue),
        title: "Rename Current Branch",
        fields: ["repository_id", "current_full_ref_name"],
        actions: actions,
        handler: actions.openRenameCurrentBranchModal
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.renameCurrentBranch.rawValue),
        title: "Rename Current Branch",
        fields: ["repository_id", "current_full_ref_name", "new_name"],
        actions: actions,
        handler: actions.renameCurrentBranch
      ),
      branchPresentationDescriptor(
        id: .init(GitBranchActionID.openCheckoutRemoteBranchModal.rawValue),
        title: "Checkout Remote Branch As",
        fields: ["repository_id", "remote_full_ref_name", "proposed_local_name"],
        actions: actions,
        handler: actions.openCheckoutRemoteBranchModal
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.checkoutRemoteBranch.rawValue),
        title: "Checkout Remote Branch",
        fields: ["repository_id", "remote_full_ref_name", "local_name"],
        actions: actions,
        handler: actions.checkoutRemoteBranch
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.switchBranch.rawValue),
        title: "Switch Branch",
        fields: ["repository_id", "full_ref_name"],
        actions: actions,
        handler: actions.switchBranch
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.deleteBranch.rawValue),
        title: "Delete Branch",
        fields: ["repository_id", "full_ref_name", "object_id"],
        actions: actions,
        handler: actions.deleteBranch
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.fastForwardBranch.rawValue),
        title: "Fast-Forward Branch",
        fields: ["repository_id", "full_ref_name"],
        actions: actions,
        handler: actions.fastForwardBranch
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.setUpstream.rawValue),
        title: "Set Upstream",
        fields: ["repository_id", "full_ref_name", "upstream_full_ref_name"],
        actions: actions,
        handler: actions.setUpstream
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.unsetUpstream.rawValue),
        title: "Unset Upstream",
        fields: ["repository_id", "full_ref_name"],
        actions: actions,
        handler: actions.unsetUpstream
      ),
      branchMutationDescriptor(
        id: .init(GitBranchActionID.deleteRemoteBranch.rawValue),
        title: "Delete Branch on Remote",
        fields: ["repository_id", "full_ref_name", "object_id"],
        actions: actions,
        handler: actions.deleteRemoteBranch
      ),
    ]
  }

  private static func branchPresentationDescriptor(
    id: ActionID,
    title: String,
    fields: [String],
    actions: GitBranchActionHandlers,
    handler: @escaping ActionHandler
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      category: .git,
      context: .gitPanel,
      payloadSchema: branchPayloadSchema(fields),
      sideEffects: [.mutatesSession],
      availability: actions.availability,
      handler: handler
    )
  }

  private static func branchMutationDescriptor(
    id: ActionID,
    title: String,
    fields: [String],
    actions: GitBranchActionHandlers,
    handler: @escaping AsyncActionHandler
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      category: .git,
      context: .gitPanel,
      payloadSchema: branchPayloadSchema(fields),
      sideEffects: [.mutatesExternalState],
      recordsActivity: true,
      handlesUnavailableAsyncDispatch: true,
      availability: actions.availability,
      asyncHandler: handler
    )
  }

  private static func branchPayloadSchema(_ fields: [String]) -> ActionPayloadSchema {
    ActionPayloadSchema(
      fields: Dictionary(
        uniqueKeysWithValues: fields.map { ($0, ActionPayloadField(.string)) }
      ))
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
}
