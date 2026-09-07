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
      gitBranchActions: .unavailable,
      remoteSyncActions: .unavailable,
      gitHubActions: .unavailable,
      snippetActions: .unavailable
    )
  }

  public static func builtIns(
    shellActions: ShellActionHandlers,
    remoteToolDescriptors: [ActionDescriptor] = [],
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
    gitBranchActions: GitBranchActionHandlers = .unavailable,
    remoteSyncActions: GitRemoteSyncActionHandlers = .unavailable,
    gitHubActions: GitHubActionHandlers = .unavailable,
    changesPaneActions: ChangesPaneActionHandlers = .unavailable,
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
        gitBranchActions: gitBranchActions,
        remoteSyncActions: remoteSyncActions,
        gitHubActions: gitHubActions,
        changesPaneActions: changesPaneActions,
        sessionRestoreDiagnosticActions: sessionRestoreDiagnosticActions,
        snippetActions: snippetActions
      ) + remoteToolDescriptors)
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
    gitHubActions: GitHubActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      gitHubActions: gitHubActions
    )
  }

  public static func builtIns(
    remoteSyncActions: GitRemoteSyncActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      remoteSyncActions: remoteSyncActions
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

  public static func builtIns(
    gitActions: GitActionHandlers,
    gitBranchActions: GitBranchActionHandlers
  ) throws -> ActionRegistry {
    try builtIns(
      shellActions: .unavailable,
      workspaceActions: .unavailable,
      gitActions: gitActions,
      gitBranchActions: gitBranchActions
    )
  }
}
