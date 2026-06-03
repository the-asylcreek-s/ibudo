import Foundation
import IbudoCore

extension ActionRegistry {
  public static func builtIns() throws -> ActionRegistry {
    try ActionRegistry(descriptors: BuiltInActions.descriptors)
  }
}

public enum BuiltInActions {
  public static let descriptors: [ActionDescriptor] = [
    descriptor(
      id: "command_palette.open",
      title: "Open Command Palette",
      category: .commandPalette,
      context: .workspace,
      availability: unavailable(
        reason: "Command palette UI is not available yet.",
        diagnosticCode: "missing_command_palette_ui"
      )
    ),
    descriptor(
      id: "settings.open",
      title: "Open Settings",
      category: .settings,
      context: .workspace,
      availability: unavailable(
        reason: "Settings UI is not available yet.",
        diagnosticCode: "missing_settings_ui"
      )
    ),
    descriptor(
      id: "pane.split_right",
      title: "Split Right",
      category: .pane,
      context: .terminalPane,
      sideEffects: [.mutatesSession],
      availability: unavailable(
        reason: "Pane runtime is not available yet.",
        diagnosticCode: "missing_pane_runtime"
      )
    ),
    descriptor(
      id: "pane.split_down",
      title: "Split Down",
      category: .pane,
      context: .terminalPane,
      sideEffects: [.mutatesSession],
      availability: unavailable(
        reason: "Pane runtime is not available yet.",
        diagnosticCode: "missing_pane_runtime"
      )
    ),
    descriptor(
      id: "terminal.clear",
      title: "Clear Terminal",
      category: .terminal,
      context: .terminalPane,
      availability: { context in
        guard context.focusedPane?.kind.isTerminalLike == true else {
          return .unavailable(ActionUnavailable(
            reason: "No focused terminal pane is available.",
            diagnosticCode: "missing_terminal_pane"
          ))
        }
        return .unavailable(ActionUnavailable(
          reason: "Terminal runtime is not available yet.",
          diagnosticCode: "missing_terminal_runtime"
        ))
      }
    ),
    descriptor(
      id: "pane.close",
      title: "Close Pane",
      category: .pane,
      context: .terminalPane,
      sideEffects: [.mutatesSession],
      availability: unavailable(
        reason: "Pane runtime is not available yet.",
        diagnosticCode: "missing_pane_runtime"
      )
    ),
    descriptor(
      id: "git.commit",
      title: "Commit",
      category: .git,
      context: .gitPanel,
      sideEffects: [.mutatesExternalState],
      recordsActivity: true,
      availability: { context in
        guard let repo = context.repo else {
          return .unavailable(ActionUnavailable(
            reason: "No Git repository is available for the focused context.",
            diagnosticCode: "missing_repo_context"
          ))
        }
        guard repo.hasStagedChanges else {
          return .unavailable(ActionUnavailable(
            reason: "No staged changes are available to commit.",
            diagnosticCode: "missing_staged_changes"
          ))
        }
        return .unavailable(ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
      }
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
      availability: { context in
        guard let repo = context.repo else {
          return .unavailable(ActionUnavailable(
            reason: "No Git repository is available for the focused context.",
            diagnosticCode: "missing_repo_context"
          ))
        }
        guard repo.selectedTarget != nil else {
          return .unavailable(ActionUnavailable(
            reason: "No Git change is selected.",
            diagnosticCode: "missing_git_selection"
          ))
        }
        return .unavailable(ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
      }
    )
  ]

  private static func unavailable(
    reason: String,
    diagnosticCode: String
  ) -> ActionAvailabilityEvaluator {
    { _ in
      .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
    }
  }

  private static func descriptor(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema = .empty,
    sideEffects: ActionSideEffects = [],
    requiresConfirmation: Bool = false,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool = false,
    availability: @escaping ActionAvailabilityEvaluator
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      category: category,
      context: context,
      payloadSchema: payloadSchema,
      sideEffects: sideEffects,
      requiresConfirmation: requiresConfirmation,
      confirmationPrompt: confirmationPrompt,
      recordsActivity: recordsActivity,
      availability: availability,
      handler: { request, _ in
        .unavailable(ActionUnavailable(
          reason: "No handler is available for \(request.id.rawValue).",
          diagnosticCode: "missing_handler"
        ))
      }
    )
  }
}
