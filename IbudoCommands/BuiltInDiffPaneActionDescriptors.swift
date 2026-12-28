import Foundation
import IbudoCore

extension BuiltInActions {
  static func diffPaneDescriptors(
    actions: DiffPaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "git.diff_pane.refresh", title: "Refresh Diff", category: .git,
        context: .diffPane, availability: actions.availability(for: .refresh),
        handler: { request, context, _ in actions.refresh(request, context) }),
      descriptor(
        id: "git.diff_pane.select_file", title: "Select Changed File", category: .git,
        context: .diffPane,
        payloadSchema: ActionPayloadSchema(fields: ["path": ActionPayloadField(.string)]),
        availability: actions.availability(for: .selectFile),
        handler: { request, context, _ in actions.selectFile(request, context) }),
      descriptor(
        id: "git.diff_pane.scope_uncommitted", title: "Show Uncommitted Changes", category: .git,
        context: .diffPane, availability: actions.availability(for: .showUncommitted),
        handler: { request, context, _ in actions.showUncommitted(request, context) }),
      descriptor(
        id: "git.diff_pane.scope_branch", title: "Show Branch Changes", category: .git,
        context: .diffPane, availability: actions.availability(for: .showBranchChanges),
        handler: { request, context, _ in actions.showBranchChanges(request, context) }),
      descriptor(
        id: "git.diff_pane.toggle_file_rail", title: "Toggle File List in Diff",
        keywords: ["changed files"], category: .git,
        context: .diffPane, availability: actions.availability(for: .toggleFileRail),
        handler: { request, context, _ in actions.toggleFileRail(request, context) }),
      descriptor(
        id: "git.diff_pane.toggle_all_files", title: "Expand or Collapse All Files",
        keywords: ["diffs"], category: .git,
        context: .diffPane, availability: actions.availability(for: .toggleAllFiles),
        handler: { request, context, _ in actions.toggleAllFiles(request, context) }),
      descriptor(
        id: "git.diff_pane.stage_selected_file", title: "Stage Selected File", category: .git,
        context: .diffPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .stageSelectedFile),
        handler: { request, context, _ in actions.stageSelectedFile(request, context) }),
      descriptor(
        id: "git.diff_pane.unstage_selected_file", title: "Unstage Selected File", category: .git,
        context: .diffPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .unstageSelectedFile),
        handler: { request, context, _ in actions.unstageSelectedFile(request, context) }),
      descriptor(
        id: "git.diff_pane.stage_all", title: "Stage All in Diff", category: .git,
        context: .diffPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .stageAll),
        handler: { request, context, _ in actions.stageAll(request, context) }),
      descriptor(
        id: "git.diff_pane.unstage_all", title: "Unstage All in Diff", category: .git,
        context: .diffPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .unstageAll),
        handler: { request, context, _ in actions.unstageAll(request, context) }),
      // The handler builds the confirmation prompt, so it can name the files at risk.
      descriptor(
        id: "git.diff_pane.revert_all", title: "Revert All in Diff", category: .git,
        context: .diffPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .revertAll),
        asyncHandler: actions.revertAll),
      descriptor(
        id: "git.diff_pane.previous_file", title: "Previous Changed File", category: .git,
        context: .diffPane, availability: actions.availability(for: .previousFile),
        handler: { request, context, _ in actions.previousFile(request, context) }),
      descriptor(
        id: "git.diff_pane.next_file", title: "Next Changed File", category: .git,
        context: .diffPane, availability: actions.availability(for: .nextFile),
        handler: { request, context, _ in actions.nextFile(request, context) }),
      descriptor(
        id: "git.diff_pane.previous_hunk", title: "Previous Change", keywords: ["hunk"],
        category: .git,
        context: .diffPane, availability: actions.availability(for: .previousHunk),
        handler: { request, context, _ in actions.previousHunk(request, context) }),
      descriptor(
        id: "git.diff_pane.next_hunk", title: "Next Change", keywords: ["hunk"], category: .git,
        context: .diffPane, availability: actions.availability(for: .nextHunk),
        handler: { request, context, _ in actions.nextHunk(request, context) }),
    ]
  }
}
