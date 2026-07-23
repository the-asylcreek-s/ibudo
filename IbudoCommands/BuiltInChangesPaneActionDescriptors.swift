import Foundation
import IbudoCore

extension BuiltInActions {
  static func changesPaneDescriptors(
    actions: ChangesPaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "git.changes.refresh", title: "Refresh Changes", category: .git,
        context: .changesPane, availability: actions.availability(for: .refresh),
        handler: { request, context, _ in actions.refresh(request, context) }),
      descriptor(
        id: "git.changes.select_file", title: "Select Changed File", category: .git,
        context: .changesPane,
        payloadSchema: ActionPayloadSchema(fields: ["path": ActionPayloadField(.string)]),
        availability: actions.availability(for: .selectFile),
        handler: { request, context, _ in actions.selectFile(request, context) }),
      descriptor(
        id: "git.changes.mode_unstaged", title: "Show Unstaged Changes", category: .git,
        context: .changesPane, availability: actions.availability(for: .selectUnstagedMode),
        handler: { request, context, _ in actions.selectUnstagedMode(request, context) }),
      descriptor(
        id: "git.changes.mode_staged", title: "Show Staged Changes", category: .git,
        context: .changesPane, availability: actions.availability(for: .selectStagedMode),
        handler: { request, context, _ in actions.selectStagedMode(request, context) }),
      descriptor(
        id: "git.changes.toggle_file_rail", title: "Toggle Changed Files", category: .git,
        context: .changesPane, availability: actions.availability(for: .toggleFileRail),
        handler: { request, context, _ in actions.toggleFileRail(request, context) }),
      descriptor(
        id: "git.changes.stage_selected_file", title: "Stage Selected File", category: .git,
        context: .changesPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .stageSelectedFile),
        handler: { request, context, _ in actions.stageSelectedFile(request, context) }),
      descriptor(
        id: "git.changes.unstage_selected_file", title: "Unstage Selected File", category: .git,
        context: .changesPane, sideEffects: [.mutatesExternalState], recordsActivity: true,
        availability: actions.availability(for: .unstageSelectedFile),
        handler: { request, context, _ in actions.unstageSelectedFile(request, context) }),
      descriptor(
        id: "git.changes.previous_file", title: "Previous Changed File", category: .git,
        context: .changesPane, availability: actions.availability(for: .previousFile),
        handler: { request, context, _ in actions.previousFile(request, context) }),
      descriptor(
        id: "git.changes.next_file", title: "Next Changed File", category: .git,
        context: .changesPane, availability: actions.availability(for: .nextFile),
        handler: { request, context, _ in actions.nextFile(request, context) }),
      descriptor(
        id: "git.changes.previous_hunk", title: "Previous Change Hunk", category: .git,
        context: .changesPane, availability: actions.availability(for: .previousHunk),
        handler: { request, context, _ in actions.previousHunk(request, context) }),
      descriptor(
        id: "git.changes.next_hunk", title: "Next Change Hunk", category: .git,
        context: .changesPane, availability: actions.availability(for: .nextHunk),
        handler: { request, context, _ in actions.nextHunk(request, context) }),
    ]
  }
}
