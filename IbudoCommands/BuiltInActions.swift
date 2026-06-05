import Foundation
import IbudoCore

extension ActionRegistry {
  public static func builtIns() throws -> ActionRegistry {
    try builtIns(shellActions: .unavailable)
  }

  public static func builtIns(shellActions: ShellActionHandlers) throws -> ActionRegistry {
    try ActionRegistry(descriptors: BuiltInActions.descriptors(shellActions: shellActions))
  }
}

public enum BuiltInActions {
  public static let descriptors: [ActionDescriptor] = descriptors(shellActions: .unavailable)

  public static func descriptors(shellActions: ShellActionHandlers) -> [ActionDescriptor] {
    var descriptors = defaultDescriptors(shellActions: shellActions)
    descriptors.append(
      descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        category: .diagnostics,
        context: .workspace,
        availability: shellActions.copyActionContextAvailability,
        handler: { _, context in shellActions.copyActionContext(context) }
      )
    )
    return descriptors
  }

  private static func defaultDescriptors(shellActions: ShellActionHandlers) -> [ActionDescriptor] {
    return commandPaletteDescriptors(
      availability: shellActions.openCommandPaletteAvailability,
      handler: { _, context in shellActions.openCommandPalette(context) }
    ) + paneAndTerminalDescriptors() + gitDescriptors()
  }

  private static func commandPaletteDescriptors(
    availability: @escaping ActionAvailabilityEvaluator,
    handler: ActionHandler?
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "command_palette.open",
        title: "Open Command Palette",
        category: .commandPalette,
        context: .workspace,
        availability: availability,
        handler: handler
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
      )
    ]
  }

  private static func paneAndTerminalDescriptors() -> [ActionDescriptor] {
    [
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
        availability: terminalClearAvailability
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
      )
    ]
  }

  private static let terminalClearAvailability: ActionAvailabilityEvaluator = { context in
    guard context.focusedPane?.kind.isTerminalLike == true else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused terminal pane is available.",
          diagnosticCode: "missing_terminal_pane"
        ))
    }
    return .unavailable(
      ActionUnavailable(
        reason: "Terminal runtime is not available yet.",
        diagnosticCode: "missing_terminal_runtime"
      ))
  }

  private static func gitDescriptors() -> [ActionDescriptor] {
    [
      descriptor(
        id: "git.commit",
        title: "Commit",
        category: .git,
        context: .gitPanel,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: gitCommitAvailability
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
      )
    ]
  }

  private static let gitCommitAvailability: ActionAvailabilityEvaluator = { context in
    guard let repo = context.repo else {
      return .unavailable(
        ActionUnavailable(
          reason: "No Git repository is available for the focused context.",
          diagnosticCode: "missing_repo_context"
        ))
    }
    guard repo.hasStagedChanges else {
      return .unavailable(
        ActionUnavailable(
          reason: "No staged changes are available to commit.",
          diagnosticCode: "missing_staged_changes"
        ))
    }
    return .unavailable(
      ActionUnavailable(
        reason: "Git runtime is not available yet.",
        diagnosticCode: "missing_git_runtime"
      ))
  }

  private static let gitDiscardAvailability: ActionAvailabilityEvaluator = { context in
    guard let repo = context.repo else {
      return .unavailable(
        ActionUnavailable(
          reason: "No Git repository is available for the focused context.",
          diagnosticCode: "missing_repo_context"
        ))
    }
    guard repo.selectedTarget != nil else {
      return .unavailable(
        ActionUnavailable(
          reason: "No Git change is selected.",
          diagnosticCode: "missing_git_selection"
        ))
    }
    return .unavailable(
      ActionUnavailable(
        reason: "Git runtime is not available yet.",
        diagnosticCode: "missing_git_runtime"
      ))
  }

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
    availability: @escaping ActionAvailabilityEvaluator,
    handler: ActionHandler? = nil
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
      handler: handler ?? { request, _ in
        .unavailable(
          ActionUnavailable(
            reason: "No handler is available for \(request.id.rawValue).",
            diagnosticCode: "missing_handler"
          ))
      }
    )
  }
}
