import Foundation
import IbudoCore

extension ActionRegistry {
  public static func builtIns() throws -> ActionRegistry {
    try builtIns(shellActions: .unavailable, workspaceTabActions: .unavailable)
  }

  public static func builtIns(
    shellActions: ShellActionHandlers,
    workspaceTabActions: WorkspaceTabActionHandlers = .unavailable
  ) throws -> ActionRegistry {
    try ActionRegistry(
      descriptors: BuiltInActions.descriptors(
        shellActions: shellActions,
        workspaceTabActions: workspaceTabActions
      ))
  }

  public static func builtIns(
    workspaceTabActions: WorkspaceTabActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(shellActions: .unavailable, workspaceTabActions: workspaceTabActions)
  }
}

public struct WorkspaceTabActionHandlers: Sendable {
  public let create: ActionHandler
  public let select: ActionHandler
  public let rename: ActionHandler
  public let close: ActionHandler

  public init(
    create: @escaping ActionHandler,
    select: @escaping ActionHandler,
    rename: @escaping ActionHandler,
    close: @escaping ActionHandler
  ) {
    self.create = create
    self.select = select
    self.rename = rename
    self.close = close
  }

  public static let unavailable = WorkspaceTabActionHandlers(
    create: unavailableHandler,
    select: unavailableHandler,
    rename: unavailableHandler,
    close: unavailableHandler
  )

  private static let unavailableHandler: ActionHandler = { _, _ in
    .unavailable(
      ActionUnavailable(
        reason: "Workspace tab runtime is not available yet.",
        diagnosticCode: "missing_workspace_tab_runtime"
      ))
  }
}

public enum BuiltInActions {
  public static let descriptors: [ActionDescriptor] = descriptors(
    shellActions: .unavailable,
    workspaceTabActions: .unavailable
  )

  public static func descriptors(
    shellActions: ShellActionHandlers,
    workspaceTabActions: WorkspaceTabActionHandlers = .unavailable
  ) -> [ActionDescriptor] {
    var descriptors = defaultDescriptors(
      shellActions: shellActions,
      workspaceTabActions: workspaceTabActions
    )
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

  private static func defaultDescriptors(
    shellActions: ShellActionHandlers,
    workspaceTabActions: WorkspaceTabActionHandlers
  ) -> [ActionDescriptor] {
    return commandPaletteDescriptors(
      availability: shellActions.openCommandPaletteAvailability,
      handler: { _, context in shellActions.openCommandPalette(context) }
    )
      + workspaceTabDescriptors(actions: workspaceTabActions)
      + paneAndTerminalDescriptors()
      + gitDescriptors()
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
      ),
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
      ),
    ]
  }

  private static func workspaceTabDescriptors(
    actions: WorkspaceTabActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace_tab.create",
        title: "New Workspace Tab",
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: { _ in .available },
        handler: actions.create
      ),
      descriptor(
        id: "workspace_tab.select",
        title: "Select Workspace Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabIDPayloadSchema,
        availability: { _ in .available },
        handler: actions.select
      ),
      descriptor(
        id: "workspace_tab.rename",
        title: "Rename Workspace Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "title": ActionPayloadField(.string),
          "workspace_tab_id": ActionPayloadField(.string),
        ]),
        sideEffects: [.mutatesSession],
        availability: { _ in .available },
        handler: actions.rename
      ),
      descriptor(
        id: "workspace_tab.close",
        title: "Close Workspace Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: { _ in .available },
        handler: actions.close
      ),
    ]
  }

  private static let workspaceTabIDPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string)
  ])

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
      ),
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
