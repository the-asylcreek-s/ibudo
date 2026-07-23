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
    changesPaneActions: ChangesPaneActionHandlers = .unavailable,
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
      changesPaneActions: changesPaneActions,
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
    changesPaneActions: ChangesPaneActionHandlers,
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
      + changesPaneDescriptors(actions: changesPaneActions)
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

  private static let workspaceCreatePayloadSchema = ActionPayloadSchema(fields: [
    "name": ActionPayloadField(.string, required: false)
  ])

  private static let sshNewPanePayloadSchema = ActionPayloadSchema(fields: [
    "host": ActionPayloadField(.string),
    "user": ActionPayloadField(.string, required: false),
    "port": ActionPayloadField(.number, required: false),
  ])

  private static let sshConnectProfilePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string)
  ])

  private static let sshProfileDraftPayloadSchema = ActionPayloadSchema(fields: [
    "draft": ActionPayloadField(.string)
  ])

  private static let sshProfileIDPayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string)
  ])

  private static let sshProfileUpdatePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
    "draft": ActionPayloadField(.string),
  ])

  private static let sshProfileRecoveryPayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "recovery_token": ActionPayloadField(.string),
    "draft": ActionPayloadField(.string),
  ])

  private static let sshProfileRevisionPayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
  ])

  private static let sshProfileDeletePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string, required: false),
    "invalid_row_token": ActionPayloadField(.string, required: false),
  ])

  private static let sshProfileFavoritePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
    "is_favorite": ActionPayloadField(.bool),
  ])

  private static let sshCredentialDeletePayloadSchema = ActionPayloadSchema(fields: [
    "profile_id": ActionPayloadField(.string),
    "expected_revision": ActionPayloadField(.string),
    "purpose": ActionPayloadField(.string),
  ])

  private static let browserOpenURLPayloadSchema = ActionPayloadSchema(fields: [
    "url": ActionPayloadField(.string, required: false),
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "profile_id": ActionPayloadField(.string, required: false),
  ])

  private static let browserPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
    "pane_id": ActionPayloadField(.string, required: false),
    "workspace_tab_id": ActionPayloadField(.string, required: false),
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
      descriptor(
        id: "workspace_tab.toggle_ssh_sidebar",
        title: "Toggle SSH Sidebar",
        category: .workspaceTab,
        context: .workspaceTab,
        sideEffects: [.mutatesSession],
        availability: actions.toggleSSHSidebarAvailability,
        handler: actions.toggleSSHSidebar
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
        id: "ssh.open_create_profile_modal",
        title: "Create SSH Profile",
        category: .ssh,
        context: .workspace,
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.openCreateProfile
      ),
      descriptor(
        id: "ssh.create_profile",
        title: "Save SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileDraftPayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.createProfile
      ),
      descriptor(
        id: "ssh.edit_profile",
        title: "Edit SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileIDPayloadSchema,
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.editProfile
      ),
      descriptor(
        id: "ssh.update_profile",
        title: "Update SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileUpdatePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.updateProfile
      ),
      descriptor(
        id: "ssh.recover_profile",
        title: "Recover SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileRecoveryPayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.recoverProfile
      ),
      descriptor(
        id: "ssh.duplicate_profile",
        title: "Duplicate SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileRevisionPayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.duplicateProfile
      ),
      descriptor(
        id: "ssh.delete_profile",
        title: "Delete SSH Profile",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileDeletePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.deleteProfileAsync,
        handler: actions.profileActions.deleteProfile
      ),
      descriptor(
        id: "ssh.delete_profile_credential",
        title: "Delete Saved SSH Credential",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshCredentialDeletePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        asyncHandler: actions.profileActions.deleteCredentialAsync,
        handler: actions.profileActions.deleteCredential
      ),
      descriptor(
        id: SSHSecretInsertionActionID.loginPassword,
        title: "Insert SSH Login Password",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        availability: actions.secretInsertionActions.loginPasswordAvailability,
        asyncHandler: actions.secretInsertionActions.insertLoginPassword
      ),
      descriptor(
        id: SSHSecretInsertionActionID.privateKeyPassphrase,
        title: "Insert SSH Key Passphrase",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        availability: actions.secretInsertionActions.keyPassphraseAvailability,
        asyncHandler: actions.secretInsertionActions.insertKeyPassphrase
      ),
      descriptor(
        id: SSHSecretInsertionActionID.administratorPassword,
        title: "Insert SSH Administrator Password",
        category: .ssh,
        context: .sshPane,
        sideEffects: [.mutatesExternalState],
        availability: actions.secretInsertionActions.administratorPasswordAvailability,
        asyncHandler: actions.secretInsertionActions.insertAdministratorPassword
      ),
      descriptor(
        id: "ssh.set_profile_favorite",
        title: "Set SSH Profile Favorite",
        category: .ssh,
        context: .workspace,
        payloadSchema: sshProfileFavoritePayloadSchema,
        sideEffects: [.mutatesExternalState],
        recordsActivity: true,
        availability: actions.profileActions.availability,
        handler: actions.profileActions.setProfileFavorite
      ),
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
        id: "ssh.connect_profile",
        title: "Connect SSH Profile",
        category: .ssh,
        context: .workspaceTab,
        payloadSchema: sshConnectProfilePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.connectProfileAvailability,
        asyncHandler: { request, context, _, execute in
          let preparation = try await actions.prepareConnectProfile(request)
          try Task.checkCancellation()
          return execute {
            actions.connectPreparedProfile(preparation, request, context)
          }
        },
        handler: { request, context, _ in actions.connectProfile(request, context) }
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
      ),
      browserPaneDescriptor(
        id: "browser.back", title: "Back", sideEffects: [.mutatesSession], actions: actions),
      browserPaneDescriptor(
        id: "browser.forward", title: "Forward", sideEffects: [.mutatesSession],
        actions: actions),
      browserPaneDescriptor(
        id: "browser.reload", title: "Reload", sideEffects: [.mutatesSession], actions: actions),
      browserPaneDescriptor(
        id: "browser.copy_url", title: "Copy URL", sideEffects: [.mutatesExternalState],
        actions: actions),
      browserPaneDescriptor(
        id: "browser.open_externally", title: "Open Externally",
        sideEffects: [.mutatesExternalState], actions: actions),
      browserPaneDescriptor(
        id: "browser.focus_webview", title: "Focus WebView", actions: actions),
      browserPaneDescriptor(
        id: "browser.focus_address_bar", title: "Focus Address Bar", actions: actions),
    ]
  }

  private static func browserPaneDescriptor(
    id: ActionID,
    title: String,
    sideEffects: ActionSideEffects = [],
    actions: BrowserActionHandlers
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      category: .browser,
      context: .browserPane,
      payloadSchema: browserPaneTargetPayloadSchema,
      sideEffects: sideEffects,
      availability: actions.paneActionAvailability,
      handler: { request, context, _ in actions.paneAction(request, context) }
    )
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

  private static func changesPaneDescriptors(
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

  static func descriptor(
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
    asyncHandler: AsyncActionHandler? = nil,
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
