import Foundation
import IbudoCore

extension ActionRegistry {
  public static func builtIns() throws -> ActionRegistry {
    try builtIns(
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
      tmuxActions: .unavailable,
      gitActions: .unavailable,
      snippetActions: .unavailable
    )
  }

  public static func builtIns(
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
    tmuxActions: TmuxActionHandlers = .unavailable,
    gitActions: GitActionHandlers = .unavailable,
    sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers = .unavailable,
    snippetActions: SnippetActionHandlers = .unavailable
  ) throws -> ActionRegistry {
    try ActionRegistry(
      descriptors: BuiltInActions.descriptors(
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
        tmuxActions: tmuxActions,
        gitActions: gitActions,
        sessionRestoreDiagnosticActions: sessionRestoreDiagnosticActions,
        snippetActions: snippetActions
      ))
  }

  public static func builtIns(
    paneActions: PaneActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      workspaceTabActions: .unavailable,
      paneActions: paneActions)
  }

  public static func builtIns(
    composerActions: ComposerActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      composerActions: composerActions)
  }

  public static func builtIns(
    workspaceTabActions: WorkspaceTabActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      workspaceTabActions: workspaceTabActions)
  }

  public static func builtIns(
    workspaceActions: WorkspaceActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(shellActions: .unavailable, workspaceActions: workspaceActions)
  }

  public static func builtIns(
    sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      sessionRestoreDiagnosticActions: sessionRestoreDiagnosticActions
    )
  }

  public static func builtIns(
    snippetActions: SnippetActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      snippetActions: snippetActions
    )
  }

  public static func builtIns(
    sshActions: SSHActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      sshActions: sshActions
    )
  }

  public static func builtIns(
    browserActions: BrowserActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      browserActions: browserActions
    )
  }

  public static func builtIns(
    filePreviewActions: FilePreviewActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      filePreviewActions: filePreviewActions
    )
  }

  public static func builtIns(
    fileTreeActions: FileTreeActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      fileTreeActions: fileTreeActions
    )
  }

  public static func builtIns(
    fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      fileSearchDiagnosticActions: fileSearchDiagnosticActions
    )
  }

  public static func builtIns(
    nvimActions: NvimActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      nvimActions: nvimActions
    )
  }

  public static func builtIns(
    inputActions: InputSendKeyActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(shellActions: .unavailable, inputActions: inputActions)
  }

  public static func builtIns(
    tmuxActions: TmuxActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      tmuxActions: tmuxActions
    )
  }

  public static func builtIns(
    gitActions: GitActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      gitActions: gitActions
    )
  }
}

public struct WorkspaceActionHandlers: Sendable {
  public let createAvailability: ActionAvailabilityEvaluator
  public let create: ActionHandler
  public let selectAvailability: ActionAvailabilityEvaluator
  public let select: ActionHandler
  public let renameAvailability: ActionAvailabilityEvaluator
  public let rename: ActionHandler
  public let deleteAvailability: ActionAvailabilityEvaluator
  public let delete: ActionHandler
  public let nextAvailability: ActionAvailabilityEvaluator
  public let next: ActionHandler
  public let previousAvailability: ActionAvailabilityEvaluator
  public let previous: ActionHandler

  public init(
    createAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    create: @escaping ActionHandler,
    selectAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    select: @escaping ActionHandler,
    renameAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    rename: @escaping ActionHandler,
    deleteAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    delete: @escaping ActionHandler,
    nextAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    next: @escaping ActionHandler,
    previousAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    previous: @escaping ActionHandler
  ) {
    self.createAvailability = createAvailability
    self.create = create
    self.selectAvailability = selectAvailability
    self.select = select
    self.renameAvailability = renameAvailability
    self.rename = rename
    self.deleteAvailability = deleteAvailability
    self.delete = delete
    self.nextAvailability = nextAvailability
    self.next = next
    self.previousAvailability = previousAvailability
    self.previous = previous
  }

  public static let unavailable = WorkspaceActionHandlers(
    createAvailability: unavailableAvailability,
    create: unavailableHandler,
    selectAvailability: unavailableAvailability,
    select: unavailableHandler,
    renameAvailability: unavailableAvailability,
    rename: unavailableHandler,
    deleteAvailability: unavailableAvailability,
    delete: unavailableHandler,
    nextAvailability: unavailableAvailability,
    next: unavailableHandler,
    previousAvailability: unavailableAvailability,
    previous: unavailableHandler
  )

  private static let unavailableAvailability: ActionAvailabilityEvaluator = { request, _ in
    .unavailable(
      ActionUnavailable(
        reason: "Workspace runtime is not available for \(request.id.rawValue).",
        diagnosticCode: "missing_workspace_runtime"
      ))
  }

  private static let unavailableHandler: ActionHandler = { request, _, _ in
    .unavailable(
      ActionUnavailable(
        reason: "Workspace runtime is not available for \(request.id.rawValue).",
        diagnosticCode: "missing_workspace_runtime"
      ))
  }
}

public struct WorkspaceTabActionHandlers: Sendable {
  public let create: ActionHandler
  public let select: ActionHandler
  public let rename: ActionHandler
  public let close: ActionHandler
  public let toggleSnippetsSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleSnippetsSidebar: ActionHandler
  public let toggleFilesSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleFilesSidebar: ActionHandler
  public let toggleGitSidebarAvailability: ActionAvailabilityEvaluator
  public let toggleGitSidebar: ActionHandler

  public init(
    create: @escaping ActionHandler,
    select: @escaping ActionHandler,
    rename: @escaping ActionHandler,
    close: @escaping ActionHandler
  ) {
    self.init(
      create: create,
      select: select,
      rename: rename,
      close: close,
      toggleSnippetsSidebarAvailability: Self.unavailableAvailability,
      toggleSnippetsSidebar: Self.unavailableHandler,
      toggleFilesSidebarAvailability: Self.unavailableAvailability,
      toggleFilesSidebar: Self.unavailableHandler,
      toggleGitSidebarAvailability: Self.unavailableAvailability,
      toggleGitSidebar: Self.unavailableHandler
    )
  }

  public init(
    create: @escaping ActionHandler,
    select: @escaping ActionHandler,
    rename: @escaping ActionHandler,
    close: @escaping ActionHandler,
    toggleSnippetsSidebarAvailability: @escaping ActionAvailabilityEvaluator,
    toggleSnippetsSidebar: @escaping ActionHandler,
    toggleFilesSidebarAvailability: @escaping ActionAvailabilityEvaluator,
    toggleFilesSidebar: @escaping ActionHandler,
    toggleGitSidebarAvailability: @escaping ActionAvailabilityEvaluator,
    toggleGitSidebar: @escaping ActionHandler
  ) {
    self.create = create
    self.select = select
    self.rename = rename
    self.close = close
    self.toggleSnippetsSidebarAvailability = toggleSnippetsSidebarAvailability
    self.toggleSnippetsSidebar = toggleSnippetsSidebar
    self.toggleFilesSidebarAvailability = toggleFilesSidebarAvailability
    self.toggleFilesSidebar = toggleFilesSidebar
    self.toggleGitSidebarAvailability = toggleGitSidebarAvailability
    self.toggleGitSidebar = toggleGitSidebar
  }

  public static let unavailable = WorkspaceTabActionHandlers(
    create: unavailableHandler,
    select: unavailableHandler,
    rename: unavailableHandler,
    close: unavailableHandler,
    toggleSnippetsSidebarAvailability: unavailableAvailability,
    toggleSnippetsSidebar: unavailableHandler,
    toggleFilesSidebarAvailability: unavailableAvailability,
    toggleFilesSidebar: unavailableHandler,
    toggleGitSidebarAvailability: unavailableAvailability,
    toggleGitSidebar: unavailableHandler
  )

  private static let unavailableAvailability: ActionAvailabilityEvaluator = { _, _ in
    .unavailable(unavailableRuntime())
  }

  private static let unavailableHandler: ActionHandler = { _, _, _ in
    .unavailable(unavailableRuntime())
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Workspace tab runtime is not available yet.",
      diagnosticCode: "missing_workspace_tab_runtime"
    )
  }
}

public struct SessionRestoreDiagnosticActionHandlers: Sendable {
  public let resetSessionRestore: ActionHandler

  public init(resetSessionRestore: @escaping ActionHandler) {
    self.resetSessionRestore = resetSessionRestore
  }

  public static let unavailable = SessionRestoreDiagnosticActionHandlers(
    resetSessionRestore: { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Session restore diagnostics are not available yet.",
          diagnosticCode: "missing_session_restore_diagnostics"
        ))
    }
  )
}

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
    tmuxActions: .unavailable,
    gitActions: .unavailable,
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
    tmuxActions: TmuxActionHandlers = .unavailable,
    gitActions: GitActionHandlers = .unavailable,
    sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers = .unavailable,
    snippetActions: SnippetActionHandlers = .unavailable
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
      tmuxActions: tmuxActions,
      gitActions: gitActions,
      sessionRestoreDiagnosticActions: sessionRestoreDiagnosticActions,
      snippetActions: snippetActions
    )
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
    tmuxActions: TmuxActionHandlers,
    gitActions: GitActionHandlers,
    sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers,
    snippetActions: SnippetActionHandlers
  ) -> [ActionDescriptor] {
    return commandPaletteDescriptors(
      availability: shellActions.openCommandPaletteAvailability,
      handler: { _, context, _ in shellActions.openCommandPalette(context) }
    )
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
      + TmuxActionHandlers.descriptors(actions: tmuxActions)
      + sessionRestoreDiagnosticDescriptors(actions: sessionRestoreDiagnosticActions)
      + snippetDescriptors(actions: snippetActions)
      + gitDescriptors(actions: gitActions)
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

  private static let optionalPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
  ])

  private static let requiredPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
  ])

  private static let paneRenamePayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "title": ActionPayloadField(.string),
  ])

  private static let paneReorderPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
    "target_index": ActionPayloadField(.number),
  ])

  private static let paneMoveToSlotPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
    "target_slot_id": ActionPayloadField(.string),
    "target_index": ActionPayloadField(.number, required: false),
  ])

  private static let paneSplitWithPanePayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
    "target_slot_id": ActionPayloadField(.string),
    "edge": ActionPayloadField(.string),
  ])

  private static let workspaceTabGotoPayloadSchema = ActionPayloadSchema(fields: [
    "index": ActionPayloadField(.number)
  ])

  private static let paneFocusInSlotPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "index": ActionPayloadField(.number),
  ])

  private static let workspaceCreatePayloadSchema = ActionPayloadSchema(fields: [
    "name": ActionPayloadField(.string, required: false)
  ])

  private static let sshNewPanePayloadSchema = ActionPayloadSchema(fields: [
    "host": ActionPayloadField(.string),
    "user": ActionPayloadField(.string, required: false),
    "port": ActionPayloadField(.number, required: false),
  ])

  private static let filePreviewOpenPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string),
    "root_path": ActionPayloadField(.string, required: false),
  ])

  private static let browserOpenURLPayloadSchema = ActionPayloadSchema(fields: [
    "url": ActionPayloadField(.string, required: false),
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "profile_id": ActionPayloadField(.string, required: false),
  ])

  private static let filePreviewPanePayloadSchema = ActionPayloadSchema(fields: [
    "pane_id": ActionPayloadField(.string, required: false)
  ])

  private static let fileTreeOptionalPathPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string, required: false)
  ])

  private static let fileTreePathPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string)
  ])

  private static let fileTreeRelativePathPayloadSchema = ActionPayloadSchema(fields: [
    "path": ActionPayloadField(.string),
    "root_path": ActionPayloadField(.string),
  ])

  private static let workspaceIDPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_id": ActionPayloadField(.string)
  ])

  private static let workspaceRenamePayloadSchema = ActionPayloadSchema(fields: [
    "name": ActionPayloadField(.string),
    "workspace_id": ActionPayloadField(.string),
  ])

  private static func workspaceActionDescriptors(
    actions: WorkspaceActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace.create",
        title: "New Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceCreatePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.createAvailability,
        handler: actions.create
      ),
      descriptor(
        id: "workspace.select",
        title: "Select Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.selectAvailability,
        handler: actions.select
      ),
      descriptor(
        id: "workspace.rename",
        title: "Rename Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceRenamePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.renameAvailability,
        handler: actions.rename
      ),
      descriptor(
        id: "workspace.delete",
        title: "Delete Workspace",
        category: .workspace,
        context: .workspace,
        payloadSchema: workspaceIDPayloadSchema,
        sideEffects: [.mutatesSession],
        requiresConfirmation: false,
        availability: actions.deleteAvailability,
        handler: actions.delete
      ),
      descriptor(
        id: "workspace.next",
        title: "Next Workspace",
        category: .workspace,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.nextAvailability,
        handler: actions.next
      ),
      descriptor(
        id: "workspace.previous",
        title: "Previous Workspace",
        category: .workspace,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.previousAvailability,
        handler: actions.previous
      ),
    ]
  }

  private static func paneActionDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    paneLifecycleDescriptors(actions: actions)
      + paneFocusDescriptors(actions: actions)
      + paneMovementDescriptors(actions: actions)
      + paneArrangementDescriptors(actions: actions)
      + paneTitleDescriptors(actions: actions)
      + paneStateDescriptors(actions: actions)
      + workspaceTabNavigationDescriptors(actions: actions)
  }

  private static func workspaceTabDescriptors(
    actions: WorkspaceTabActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace_tab.create",
        title: "New Tab",
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: { _, _ in .available },
        handler: actions.create
      ),
      descriptor(
        id: "workspace_tab.select",
        title: "Select Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabIDPayloadSchema,
        availability: { _, _ in .available },
        handler: actions.select
      ),
      descriptor(
        id: "workspace_tab.rename",
        title: "Rename Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "title": ActionPayloadField(.string),
          "workspace_tab_id": ActionPayloadField(.string),
        ]),
        sideEffects: [.mutatesSession],
        availability: { _, _ in .available },
        handler: actions.rename
      ),
      descriptor(
        id: "workspace_tab.close",
        title: "Close Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabIDPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: { _, _ in .available },
        handler: actions.close
      ),
      descriptor(
        id: "workspace_tab.toggle_snippets_sidebar",
        title: "Toggle Snippets Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleSnippetsSidebarAvailability,
        handler: actions.toggleSnippetsSidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_files_sidebar",
        title: "Toggle Files Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleFilesSidebarAvailability,
        handler: actions.toggleFilesSidebar
      ),
      descriptor(
        id: "workspace_tab.toggle_git_sidebar",
        title: "Toggle Git Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleGitSidebarAvailability,
        handler: actions.toggleGitSidebar
      ),
    ]
  }

  private static let workspaceTabIDPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string)
  ])

  private static func terminalConfigDescriptors(
    actions: TerminalConfigActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "terminal.reload_config",
        title: "Reload Terminal Config",
        category: .terminal,
        context: .workspace,
        sideEffects: [.mutatesConfig],
        recordsActivity: true,
        availability: actions.reloadConfigAvailability,
        handler: { _, context, _ in actions.reloadConfig(context) }
      )
    ]
  }

  private static func sshDescriptors(actions: SSHActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "ssh.import_openssh_config",
        title: "Import OpenSSH Config",
        category: .ssh,
        context: .workspace,
        availability: actions.importOpenSSHConfigAvailability,
        handler: { request, context, _ in actions.importOpenSSHConfig(request, context) }
      ),
      descriptor(
        id: "ssh.open_new_pane_modal",
        title: "Open New SSH Pane Modal",
        category: .ssh,
        context: .workspaceTab,
        availability: actions.openNewPaneModalAvailability,
        handler: { request, context, _ in actions.openNewPaneModal(request, context) }
      ),
      descriptor(
        id: "ssh.new_pane",
        title: "New SSH Pane",
        category: .ssh,
        context: .workspaceTab,
        payloadSchema: sshNewPanePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.newPaneAvailability,
        handler: { request, context, _ in actions.newPane(request, context) }
      ),
    ]
  }

  private static func browserDescriptors(actions: BrowserActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "browser.open_url",
        title: "New Browser Pane",
        category: .browser,
        context: .workspaceTab,
        payloadSchema: browserOpenURLPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openURLAvailability,
        handler: { request, context, _ in actions.openURL(request, context) }
      )
    ]
  }

  private static func filePreviewDescriptors(actions: FilePreviewActionHandlers)
    -> [ActionDescriptor]
  {
    [
      descriptor(
        id: "file_preview.choose_local_file",
        title: "Open Local File Preview",
        category: .filePreview,
        context: .workspaceTab,
        availability: actions.chooseLocalFileAvailability,
        handler: { request, context, _ in actions.chooseLocalFile(request, context) }
      ),
      descriptor(
        id: "file_preview.open",
        title: "Open File Preview",
        category: .filePreview,
        context: .workspaceTab,
        payloadSchema: filePreviewOpenPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openAvailability,
        handler: { request, context, _ in actions.open(request, context) }
      ),
      descriptor(
        id: "file_preview.refresh",
        title: "Refresh Preview",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.refreshAvailability,
        handler: { request, context, _ in actions.refresh(request, context) }
      ),
      descriptor(
        id: "file_preview.copy_path",
        title: "Copy Preview Path",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.copyPathAvailability,
        handler: { request, context, _ in actions.copyPath(request, context) }
      ),
      descriptor(
        id: "file_preview.copy_selection",
        title: "Copy Preview Selection",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.copySelectionAvailability,
        handler: { request, context, _ in actions.copySelection(request, context) }
      ),
      descriptor(
        id: "file_preview.reveal_in_finder",
        title: "Reveal Preview in Finder",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.revealInFinderAvailability,
        handler: { request, context, _ in actions.revealInFinder(request, context) }
      ),
      descriptor(
        id: "file_preview.open_externally",
        title: "Open Preview Externally",
        category: .filePreview,
        context: .filePreviewPane,
        payloadSchema: filePreviewPanePayloadSchema,
        availability: actions.openExternallyAvailability,
        handler: { request, context, _ in actions.openExternally(request, context) }
      ),
    ]
  }

  private static func fileTreeDescriptors(actions: FileTreeActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "file_tree.open_preview",
        title: "Open Preview",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: filePreviewOpenPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.openPreviewAvailability,
        handler: { request, context, _ in actions.openPreview(request, context) }
      ),
      descriptor(
        id: "file_tree.refresh",
        title: "Refresh Files",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreeOptionalPathPayloadSchema,
        availability: actions.refreshAvailability,
        handler: { request, context, _ in actions.refresh(request, context) }
      ),
      descriptor(
        id: "file_tree.copy_path",
        title: "Copy Path",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.copyPathAvailability,
        handler: { request, context, _ in actions.copyPath(request, context) }
      ),
      descriptor(
        id: "file_tree.copy_relative_path",
        title: "Copy Relative Path",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreeRelativePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.copyRelativePathAvailability,
        handler: { request, context, _ in actions.copyRelativePath(request, context) }
      ),
      descriptor(
        id: "file_tree.reveal_in_finder",
        title: "Reveal in Finder",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.revealInFinderAvailability,
        handler: { request, context, _ in actions.revealInFinder(request, context) }
      ),
      descriptor(
        id: "file_tree.open_externally",
        title: "Open Externally",
        category: .fileTree,
        context: .fileTreePanel,
        payloadSchema: fileTreePathPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.openExternallyAvailability,
        handler: { request, context, _ in actions.openExternally(request, context) }
      ),
      descriptor(
        id: "file_tree.toggle_dotfiles",
        title: "Toggle Dotfiles",
        category: .fileTree,
        context: .fileTreePanel,
        availability: actions.toggleDotfilesAvailability,
        handler: { request, context, _ in actions.toggleDotfiles(request, context) }
      ),
      descriptor(
        id: "file_tree.toggle_noise",
        title: "Toggle Noise",
        category: .fileTree,
        context: .fileTreePanel,
        availability: actions.toggleNoiseAvailability,
        handler: { request, context, _ in actions.toggleNoise(request, context) }
      ),
    ]
  }

  private static func sessionRestoreDiagnosticDescriptors(
    actions: SessionRestoreDiagnosticActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "diagnostics.reset_session_restore",
        title: "Reset Session Restore",
        category: .diagnostics,
        context: .workspace,
        sideEffects: [.mutatesSession],
        requiresConfirmation: true,
        confirmationPrompt: ActionConfirmationPrompt(
          id: "reset-session-restore",
          title: "Reset Session Restore",
          message: "Clear saved session restore state?",
          destructive: true
        ),
        availability: { _, _ in .available },
        handler: actions.resetSessionRestore
      )
    ]
  }

  private static func fileSearchDiagnosticDescriptors(
    actions: FileSearchDiagnosticActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "diagnostics.rebuild_indexes",
        title: "Rebuild Indexes",
        category: .diagnostics,
        context: .workspaceTab,
        recordsActivity: true,
        availability: actions.rebuildIndexesAvailability,
        handler: { request, context, _ in actions.rebuildIndexes(request, context) }
      ),
      descriptor(
        id: "diagnostics.reset_file_search_index",
        title: "Reset File Search Index",
        category: .diagnostics,
        context: .workspaceTab,
        recordsActivity: true,
        availability: actions.resetFileSearchIndexAvailability,
        handler: { request, context, _ in actions.resetFileSearchIndex(request, context) }
      ),
    ]
  }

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

  private static func snippetDescriptors(actions: SnippetActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "snippet.paste",
        title: "Paste Snippet",
        category: .snippets,
        context: .workspace,
        payloadSchema: snippetIDPayloadSchema,
        availability: actions.pasteAvailability,
        handler: actions.paste
      ),
      descriptor(
        id: "snippet.copy",
        title: "Copy Snippet",
        category: .snippets,
        context: .workspace,
        payloadSchema: snippetIDPayloadSchema,
        availability: actions.copyAvailability,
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
        handler: actions.delete
      ),
    ]
  }

  private static func composerDescriptors(actions: ComposerActionHandlers) -> [ActionDescriptor] {
    [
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
        title: "Send Composer",
        category: .composer,
        context: .composer,
        sideEffects: [.mutatesExternalState],
        availability: actions.sendAvailability,
        handler: actions.send
      ),
      descriptor(
        id: "composer.clear",
        title: "Clear Composer",
        category: .composer,
        context: .composer,
        availability: actions.clearAvailability,
        handler: actions.clear
      ),
    ]
  }

  private static let terminalClearAvailability: ActionAvailabilityEvaluator = { _, context in
    guard context.commandDeliveryTargetPane?.kind.isTerminalLike == true else {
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

  private static func gitDescriptors(actions: GitActionHandlers) -> [ActionDescriptor] {
    [
      descriptor(
        id: "git.open_changes",
        title: "Open Changes",
        category: .git,
        context: .gitPanel,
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

  private static let gitDiscardAvailability: ActionAvailabilityEvaluator = { _, _ in
    return .unavailable(
      ActionUnavailable(
        reason: "Discarding Git changes is outside the current Git sidebar contract.",
        diagnosticCode: "git_discard_unavailable"
      ))
  }

  private static func unavailable(
    reason: String,
    diagnosticCode: String
  ) -> ActionAvailabilityEvaluator {
    { _, _ in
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

extension BuiltInActions {
  fileprivate static func paneLifecycleDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.split_right",
        title: "Split Right",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.splitRightAvailability,
        handler: actions.splitRight
      ),
      descriptor(
        id: "pane.split_down",
        title: "Split Down",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.splitDownAvailability,
        handler: actions.splitDown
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
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.closeAvailability,
        handler: actions.close
      ),
    ]
  }

  fileprivate static func paneFocusDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.focus",
        title: "Focus Pane",
        category: .pane,
        context: .terminalPane,
        payloadSchema: requiredPaneTargetPayloadSchema,
        availability: actions.focusAvailability,
        handler: actions.focus
      ),
      descriptor(
        id: "pane.focus_left",
        title: "Focus Left Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusLeftAvailability,
        handler: actions.focusLeft
      ),
      descriptor(
        id: "pane.focus_right",
        title: "Focus Right Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusRightAvailability,
        handler: actions.focusRight
      ),
      descriptor(
        id: "pane.focus_up",
        title: "Focus Up Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusUpAvailability,
        handler: actions.focusUp
      ),
      descriptor(
        id: "pane.focus_down",
        title: "Focus Down Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusDownAvailability,
        handler: actions.focusDown
      ),
    ]
  }

  fileprivate static func paneMovementDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.move_left",
        title: "Move Pane to Left Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveLeftAvailability,
        handler: actions.moveLeft
      ),
      descriptor(
        id: "pane.move_right",
        title: "Move Pane to Right Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveRightAvailability,
        handler: actions.moveRight
      ),
      descriptor(
        id: "pane.move_up",
        title: "Move Pane to Up Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveUpAvailability,
        handler: actions.moveUp
      ),
      descriptor(
        id: "pane.move_down",
        title: "Move Pane to Down Split",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveDownAvailability,
        handler: actions.moveDown
      ),
    ]
  }

  fileprivate static func paneArrangementDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.reorder_in_slot",
        title: "Reorder Pane In Slot",
        category: .pane,
        context: .terminalPane,
        payloadSchema: paneReorderPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.reorderInSlotAvailability,
        handler: actions.reorderInSlot
      ),
      descriptor(
        id: "pane.move_to_slot",
        title: "Move Pane To Slot",
        category: .pane,
        context: .terminalPane,
        payloadSchema: paneMoveToSlotPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveToSlotAvailability,
        handler: actions.moveToSlot
      ),
      descriptor(
        id: "pane.split_with_pane",
        title: "Split with Pane",
        category: .pane,
        context: .terminalPane,
        payloadSchema: paneSplitWithPanePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.splitWithPaneAvailability,
        handler: actions.splitWithPane
      ),
      descriptor(
        id: "pane.focus_in_slot",
        title: "Focus Pane in Slot",
        category: .pane,
        context: .workspaceTab,
        payloadSchema: paneFocusInSlotPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.focusInSlotAvailability,
        handler: actions.focusInSlot
      ),
    ]
  }

  fileprivate static func paneTitleDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.rename",
        title: "Rename Pane",
        category: .pane,
        context: .terminalPane,
        payloadSchema: paneRenamePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.renameAvailability,
        handler: actions.rename
      ),
      descriptor(
        id: "pane.clear_title",
        title: "Clear Pane Title",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.clearTitleAvailability,
        handler: actions.clearTitle
      ),
    ]
  }

  fileprivate static func paneStateDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.toggle_maximize",
        title: "Toggle Maximize",
        category: .pane,
        context: .terminalPane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.toggleMaximizeAvailability,
        handler: actions.toggleMaximize
      )
    ]
  }

  fileprivate static func workspaceTabNavigationDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace_tab.next",
        title: "Next Workspace Tab",
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.tabNextAvailability,
        handler: actions.tabNext
      ),
      descriptor(
        id: "workspace_tab.previous",
        title: "Previous Workspace Tab",
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.tabPreviousAvailability,
        handler: actions.tabPrevious
      ),
      descriptor(
        id: "workspace_tab.goto",
        title: "Go to Workspace Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabGotoPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.tabGotoAvailability,
        handler: actions.tabGoto
      ),
    ]
  }
}
