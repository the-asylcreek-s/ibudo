import Foundation
import IbudoCore

public enum BuiltInActions {
  public static let descriptors: [ActionDescriptor] = descriptors(
    shellActions: .unavailable,
    workspaceActions: .unavailable,
    workspaceTabActions: .unavailable,
    paneActions: .unavailable,
    composerActions: .unavailable,
    terminalConfigActions: .unavailable,
    inputActions: .unavailable,
    sshActions: .unavailable,
    browserActions: .unavailable,
    filePreviewActions: .unavailable,
    fileTreeActions: .unavailable,
    fileSearchDiagnosticActions: .unavailable,
    nvimActions: .unavailable,
    gitActions: .unavailable,
    gitBranchActions: .unavailable,
    remoteSyncActions: .unavailable,
    gitHubActions: .unavailable,
    snippetActions: .unavailable
  )

  public static func descriptors(
    shellActions: ShellActionHandlers,
    workspaceActions: WorkspaceActionHandlers = .unavailable,
    workspaceTabActions: WorkspaceTabActionHandlers = .unavailable,
    paneActions: PaneActionHandlers = .unavailable,
    composerActions: ComposerActionHandlers = .unavailable,
    terminalConfigActions: TerminalConfigActionHandlers = .unavailable,
    inputActions: InputSendKeyActionHandlers = .unavailable,
    sshActions: SSHActionHandlers = .unavailable,
    browserActions: BrowserActionHandlers = .unavailable,
    filePreviewActions: FilePreviewActionHandlers = .unavailable,
    fileTreeActions: FileTreeActionHandlers = .unavailable,
    fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers = .unavailable,
    nvimActions: NvimActionHandlers = .unavailable,
    gitActions: GitActionHandlers = .unavailable,
    gitBranchActions: GitBranchActionHandlers = .unavailable,
    remoteSyncActions: GitRemoteSyncActionHandlers = .unavailable,
    gitHubActions: GitHubActionHandlers = .unavailable,
    diffPaneActions: DiffPaneActionHandlers = .unavailable,
    sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers = .unavailable,
    snippetActions: SnippetActionHandlers = .unavailable,
    programs: @escaping @MainActor @Sendable () -> [TerminalProgram] = { [] }
  ) -> [ActionDescriptor] {
    var descriptors = defaultDescriptors(
      shellActions: shellActions,
      workspaceActions: workspaceActions,
      workspaceTabActions: workspaceTabActions,
      paneActions: paneActions,
      composerActions: composerActions,
      terminalConfigActions: terminalConfigActions,
      inputActions: inputActions,
      sshActions: sshActions,
      browserActions: browserActions,
      filePreviewActions: filePreviewActions,
      fileTreeActions: fileTreeActions,
      fileSearchDiagnosticActions: fileSearchDiagnosticActions,
      nvimActions: nvimActions,
      gitActions: gitActions,
      gitBranchActions: gitBranchActions,
      remoteSyncActions: remoteSyncActions,
      gitHubActions: gitHubActions,
      diffPaneActions: diffPaneActions,
      sessionRestoreDiagnosticActions: sessionRestoreDiagnosticActions,
      snippetActions: snippetActions
    )
    descriptors += programDescriptors(
      programs: programs, paneActions: paneActions, tabActions: workspaceTabActions,
      floatingPane: shellActions.floatingPane)
    descriptors.append(
      descriptor(
        id: "diagnostics.copy_action_context",
        title: "Copy Action Context",
        category: .diagnostics,
        context: .workspace,
        availability: shellActions.copyActionContextAvailability,
        handler: { _, context, _ in shellActions.copyActionContext(context) }
      )
    )
    descriptors.append(
      descriptor(
        id: "usage.show_report",
        title: "Show Usage Report",
        category: .diagnostics,
        context: .workspace,
        availability: { _, _ in
          shellActions.showUsageReport == nil
            ? .unavailable(
              ActionUnavailable(
                reason: "Usage report is not available.", diagnosticCode: "missing_usage_report"))
            : .available
        },
        handler: { _, context, _ in
          shellActions.showUsageReport?(context)
            ?? .unavailable(
              ActionUnavailable(
                reason: "Usage report is not available.", diagnosticCode: "missing_usage_report"))
        }
      )
    )
    return descriptors
  }

  private static func defaultDescriptors(
    shellActions: ShellActionHandlers,
    workspaceActions: WorkspaceActionHandlers,
    workspaceTabActions: WorkspaceTabActionHandlers,
    paneActions: PaneActionHandlers,
    composerActions: ComposerActionHandlers,
    terminalConfigActions: TerminalConfigActionHandlers,
    inputActions: InputSendKeyActionHandlers,
    sshActions: SSHActionHandlers,
    browserActions: BrowserActionHandlers,
    filePreviewActions: FilePreviewActionHandlers,
    fileTreeActions: FileTreeActionHandlers,
    fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers,
    nvimActions: NvimActionHandlers,
    gitActions: GitActionHandlers,
    gitBranchActions: GitBranchActionHandlers,
    remoteSyncActions: GitRemoteSyncActionHandlers,
    gitHubActions: GitHubActionHandlers,
    diffPaneActions: DiffPaneActionHandlers,
    sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers,
    snippetActions: SnippetActionHandlers
  ) -> [ActionDescriptor] {
    return commandPaletteDescriptors(
      availability: shellActions.openCommandPaletteAvailability,
      handler: { _, context, _ in shellActions.openCommandPalette(context) },
      scopeHandler: shellActions.openPaletteScope,
      settingsHandler: shellActions.openSettings,
      addServerHandler: shellActions.addServer,
      editProgramsHandler: shellActions.editPrograms,
      checkForUpdatesHandler: shellActions.checkForUpdates,
      setServerEnabledAvailability: shellActions.setServerEnabledAvailability,
      setServerEnabledHandler: shellActions.setServerEnabled
    )
      + panePopupDescriptors(shellActions.panePopup)
      + floatingPaneDescriptors(shellActions.floatingPane)
      + workspaceActionDescriptors(actions: workspaceActions)
      + workspaceTabDescriptors(actions: workspaceTabActions)
      + paneActionDescriptors(actions: paneActions)
      + composerDescriptors(actions: composerActions)
      + terminalConfigDescriptors(actions: terminalConfigActions)
      + InputSendKeyActionHandlers.descriptors(actions: inputActions)
      + sshDescriptors(actions: sshActions)
      + browserDescriptors(actions: browserActions)
      + filePreviewDescriptors(actions: filePreviewActions)
      + fileTreeDescriptors(actions: fileTreeActions)
      + fileSearchDiagnosticDescriptors(actions: fileSearchDiagnosticActions)
      + NvimActionHandlers.descriptors(actions: nvimActions)
      + sessionRestoreDiagnosticDescriptors(actions: sessionRestoreDiagnosticActions)
      + snippetDescriptors(actions: snippetActions)
      + gitDescriptors(actions: gitActions, branchActions: gitBranchActions)
      + gitRemoteSyncDescriptors(actions: remoteSyncActions)
      + gitHubDescriptors(actions: gitHubActions)
      + diffPaneDescriptors(actions: diffPaneActions)
  }

  static func descriptor(
    id: ActionID,
    title: String,
    keywords: [String] = [],
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema = .empty,
    sideEffects: ActionSideEffects = [],
    requiresConfirmation: Bool = false,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool = false,
    handlesUnavailableAsyncDispatch: Bool = false,
    availability: @escaping ActionAvailabilityEvaluator,
    paletteOptions: (@Sendable (ActionContextSnapshot) -> ActionPaletteOptions)? = nil,
    listsInPaletteRoot: Bool = true,
    asyncHandler: AsyncActionHandler? = nil,
    handler: ActionHandler? = nil
  ) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: title,
      keywords: keywords,
      category: category,
      context: context,
      payloadSchema: payloadSchema,
      sideEffects: sideEffects,
      requiresConfirmation: requiresConfirmation,
      confirmationPrompt: confirmationPrompt,
      recordsActivity: recordsActivity,
      handlesUnavailableAsyncDispatch: handlesUnavailableAsyncDispatch,
      availability: availability,
      paletteOptions: paletteOptions,
      listsInPaletteRoot: listsInPaletteRoot,
      asyncHandler: asyncHandler,
      handler: handler ?? { request, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "No handler is available for \(request.id.rawValue).",
            diagnosticCode: "missing_handler"
          ))
      }
    )
  }
}
