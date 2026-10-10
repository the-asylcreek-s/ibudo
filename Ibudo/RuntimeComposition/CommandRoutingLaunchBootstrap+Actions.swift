import Bonsplit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

typealias RuntimeLaunchWorkspaceTabStoreLookup =
  @MainActor @Sendable (ActionContextSnapshot) -> WorkspaceTabStore?
@MainActor
struct RuntimeLaunchEarlyActionHandlerAssembly {
  let snippetActions: SnippetActionHandlers
  let sshActions: SSHActionHandlers
  let workspaceTabStore: RuntimeLaunchWorkspaceTabStoreLookup
}
@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeEarlyHandlers(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly
  ) -> RuntimeLaunchEarlyActionHandlerAssembly {
    let workspaceTabStore: RuntimeLaunchWorkspaceTabStoreLookup = { context in
      if let tabID = context.workspaceTab?.id {
        return foundation.workspaceStore().workspace(containingTabID: tabID)?.tabStore
      }
      if let workspaceID = context.workspace?.id {
        return foundation.workspaceStore().workspaceRuntimeOwner(for: workspaceID)?.tabStore
      }
      return nil
    }
    let snippetActions = makeSnippetActions(
      inputs: inputs,
      foundation: foundation,
      terminalRegistry: terminal.registryAssembly.registry,
      workspaceTabStore: workspaceTabStore
    )
    let sshActions = makeSSHActions(
      inputs: inputs,
      foundation: foundation,
      terminal: terminal,
      workspaceTabStore: workspaceTabStore
    )
    return RuntimeLaunchEarlyActionHandlerAssembly(
      snippetActions: snippetActions,
      sshActions: sshActions,
      workspaceTabStore: workspaceTabStore
    )
  }
  private static func makeSnippetActions(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminalRegistry: TerminalRuntimeRegistry,
    workspaceTabStore: @escaping RuntimeLaunchWorkspaceTabStoreLookup
  ) -> SnippetActionHandlers {
    let snippetStore = foundation.snippetStore
    let runtimeReference = foundation.runtimeReference
    let openSnippetEditor = inputs.presentation.openSnippetEditor
    let openSnippetCreateEditor = inputs.presentation.openSnippetCreateEditor
    let copyToPasteboard = inputs.presentation.copyToPasteboard
    return SnippetActionHandlers(
      snippet: { id in try snippetStore.snippet(id: id) },
      create: { draft in
        let snippet = try snippetStore.create(
          id: SnippetID(UUID().uuidString),
          draft: draft,
          at: Date()
        )
        runOnMainActor { runtimeReference.runtime?.refreshSnippets() }
        return snippet
      },
      openCreateModal: {
        runOnMainActor(openSnippetCreateEditor)
      },
      edit: { id in
        guard let snippet = try snippetStore.snippet(id: id) else {
          return
        }
        runOnMainActor {
          guard let runtime = runtimeReference.runtime else {
            openSnippetEditor(snippet)
            return
          }
          runtime.openSnippetEditor(snippet, sendIntent: openSnippetEditor)
        }
      },
      update: { id, draft in
        let snippet = try snippetStore.update(id: id, draft: draft, at: Date())
        runOnMainActor { runtimeReference.runtime?.refreshSnippets() }
        return snippet
      },
      delete: { id in
        let didDelete = try snippetStore.delete(id: id)
        if didDelete {
          runOnMainActor { runtimeReference.runtime?.refreshSnippets() }
        }
        return didDelete
      },
      copyBody: { text in
        runOnMainActor { copyToPasteboard(text) }
      },
      pasteIntoComposer: { context, body in
        MainActor.assumeIsolated {
          guard let tabID = context.workspaceTab?.id,
            let store = workspaceTabStore(context),
            let tab = store.tabs.first(where: { $0.id == tabID })
          else {
            return .unavailable(
              ActionUnavailable(
                reason: "The focused composer is no longer available.",
                diagnosticCode: "missing_composer_target"
              ))
          }
          _ = store.updateComposerDraftBody(
            tab.composerState.composerDraft.bodyText + body,
            for: tabID
          )
          runtimeReference.runtime?.refreshActionContextProjection()
          return .succeeded
        }
      },
      pasteSnippet: { paneContentID, body in
        MainActor.assumeIsolated {
          snippetPasteResult(from: terminalRegistry.pasteText(body, to: paneContentID))
        }
      }
    )
  }
  private static func makeSSHActions(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly,
    workspaceTabStore: @escaping RuntimeLaunchWorkspaceTabStoreLookup
  ) -> SSHActionHandlers {
    let importOpenSSHConfig = inputs.presentation.importOpenSSHConfig
    let profileActions = SSHProfileActionHandlers(
      readProfile: inputs.ssh.readProfile,
      readRecoveryIntent: inputs.ssh.readRecoveryIntent,
      readInvalidDeletionToken: inputs.ssh.readInvalidDeletionToken,
      createProfile: inputs.ssh.createProfile,
      updateProfile: inputs.ssh.updateProfile,
      recoverProfile: inputs.ssh.recoverProfile,
      duplicateProfile: inputs.ssh.duplicateProfile,
      deleteProfile: inputs.ssh.deleteProfile,
      deleteInvalidProfile: inputs.ssh.deleteInvalidProfile,
      setFavorite: inputs.ssh.setFavorite,
      requestCredentialDeletion: { _, _, _ in .succeeded },
      coordinateProfileDeletion: inputs.ssh.coordinateProfileDeletion,
      coordinateCredentialDeletion: inputs.ssh.coordinateCredentialDeletion,
      refresh: inputs.ssh.refreshProfileAction,
      present: inputs.ssh.presentProfileAction
    )
    let secretInsertionActions = SSHSecretInsertionRuntimeComposition.live(
      inputs: inputs,
      foundation: foundation,
      terminal: terminal
    ).actionHandlers()
    return SSHActionHandlers(
      resolveProfileIdentity: inputs.ssh.resolveProfileIdentity,
      importOpenSSHConfigAvailability: { _, context in
        RuntimeLaunchBootstrap.isMainWindowSSHImportContext(context)
          ? .available
          : .unavailable(
            ActionUnavailable(
              reason: "SSH import is available from the main window.",
              diagnosticCode: "ssh_import_requires_main_window"
            ))
      },
      importOpenSSHConfig: importOpenSSHConfig,
      retryRemoteHelperAvailability: { _, context in
        guard Thread.isMainThread else { return .unavailable(remoteHelperRetryUnavailable) }
        return MainActor.assumeIsolated {
          remoteHelperRetryTarget(context, foundation: foundation, terminal: terminal) != nil
            ? .available : .unavailable(remoteHelperRetryUnavailable)
        }
      },
      retryRemoteHelper: { request, context, _ in
        guard Thread.isMainThread else { return .unavailable(remoteHelperRetryUnavailable) }
        return MainActor.assumeIsolated {
          guard
            let paneID = remoteHelperRetryTarget(
              context, foundation: foundation, terminal: terminal),
            terminal.registryAssembly.registry.retrySSHRemoteCapability(for: paneID)
          else { return .unavailable(remoteHelperRetryUnavailable) }
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      },
      uploadFilesAvailability: { _, _ in
        guard Thread.isMainThread else { return .unavailable(uploadFilesUnavailable) }
        return MainActor.assumeIsolated {
          terminal.registryAssembly.registry.uploadSessionOptions().isEmpty
            ? .unavailable(uploadFilesUnavailable) : .available
        }
      },
      uploadFiles: { request, context, _ in
        guard Thread.isMainThread else { return .unavailable(uploadFilesUnavailable) }
        return MainActor.assumeIsolated {
          guard foundation.runtimeReference.runtime?.openUploadPicker(
            context: context, request: request) == true
          else { return .unavailable(uploadFilesUnavailable) }
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      },
      profileActions: profileActions,
      secretInsertionActions: secretInsertionActions,
      createPaneIdentity: { identity, context in
        MainActor.assumeIsolated {
          let result = createSSHPane(
            identity: identity,
            context: context,
            foundation: foundation,
            terminal: terminal,
            workspaceTabStore: workspaceTabStore
          )
          if case .succeeded = result,
            case .profile(let profileID, _, _) = identity
          {
            recordProfileLaunchAttempt(
              profileID: profileID,
              inputs: inputs.ssh
            )
          }
          return result
        }
      }
    )
  }

  private nonisolated static let uploadFilesUnavailable = ActionUnavailable(
    reason: "Connect to a managed SSH session to copy files.",
    diagnosticCode: "ssh_upload_requires_managed_session"
  )

  private nonisolated static let remoteHelperRetryUnavailable = ActionUnavailable(
    reason: "Select an SSH pane whose remote helper needs retrying.",
    diagnosticCode: "ssh_remote_helper_retry_unavailable"
  )

  private static func remoteHelperRetryTarget(
    _ context: ActionContextSnapshot,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly
  ) -> PaneContentID? {
    guard let pane = context.selectedPane, pane.kind == .sshTerminal,
      let owner = foundation.runtimeReference.runtime?.paneOwner(for: pane.id),
      owner.workspaceID == context.workspace?.id,
      owner.workspaceTabID == context.workspaceTab?.id,
      owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })?
        .paneContents.contains(where: { $0.id == pane.id && $0.kind == .sshTerminal }) == true,
      terminal.registryAssembly.registry.canRetrySSHRemoteCapability(for: pane.id)
    else { return nil }
    return pane.id
  }

  private static func recordProfileLaunchAttempt(
    profileID: UUID,
    inputs: RuntimeLaunchInputs.SSH
  ) {
    let attemptedAt = inputs.launchAttemptClock()
    inputs.launchAttemptScheduler {
      let outcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>
      do {
        outcome = try inputs.recordLaunchAttempt(profileID, attemptedAt)
      } catch {
        inputs.recordLaunchAttemptDiagnostic(
          SSHProfileLaunchAttemptDiagnostic(
            operation: "record_launch_attempt",
            result: "failed",
            failureCode: .persistenceUnavailable
          ))
        return
      }
      switch outcome {
      case .succeeded:
        runOnMainActor(inputs.refreshProfiles)
      case .missing:
        recordLaunchAttemptFailure(.missing, inputs: inputs)
      case .stale:
        recordLaunchAttemptFailure(.stale, inputs: inputs)
      case .unavailable:
        recordLaunchAttemptFailure(.unavailable, inputs: inputs)
      case .failed(.persistenceUnavailable):
        recordLaunchAttemptFailure(.persistenceUnavailable, inputs: inputs)
      case .failed(.transactionFailed):
        recordLaunchAttemptFailure(.transactionFailed, inputs: inputs)
      }
    }
  }

  private nonisolated static func recordLaunchAttemptFailure(
    _ failureCode: SSHProfileLaunchAttemptFailureCode,
    inputs: RuntimeLaunchInputs.SSH
  ) {
    inputs.recordLaunchAttemptDiagnostic(
      SSHProfileLaunchAttemptDiagnostic(
        operation: "record_launch_attempt",
        result: "failed",
        failureCode: failureCode
      ))
  }
  private static func createSSHPane(
    identity: SSHPaneLaunchIdentity,
    context: ActionContextSnapshot,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly,
    workspaceTabStore: RuntimeLaunchWorkspaceTabStoreLookup
  ) -> SSHPaneCreationResult {
    let contextualStore = workspaceTabStore(context)
    guard contextualStore != nil || (context.workspace == nil && context.workspaceTab == nil) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab is no longer available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }
    let store = contextualStore ?? foundation.workspaceStore().selectedTabStore
    let targetTabID = context.workspaceTab?.id ?? store.selectedTabID
    let creation = SSHPaneCreationContext(
      identity: identity,
      actionContext: context,
      store: store,
      targetTabID: targetTabID,
      foundation: foundation,
      terminal: terminal
    )
    if let surface = foundation.surfaceRegistry.surface(for: targetTabID) {
      return createSSHPane(
        creation,
        surface: surface
      )
    }
    return createSSHPaneWithoutSurface(creation)
  }
  private static func createSSHPane(
    _ creation: SSHPaneCreationContext,
    surface: BonsplitWorkspaceTabSurface
  ) -> SSHPaneCreationResult {
    guard
      let pane = creation.store.reserveSSHTerminalPaneContent(
        launchIdentity: creation.identity,
        in: creation.targetTabID
      )
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab is no longer available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }
    switch surface.performAppendPaneContent(pane) {
    case .succeeded:
      creation.terminal.bootstrap.prepare(pane, in: creation.targetTabID)
      _ = creation.foundation.runtimeReference.runtime?.focusPaneKeyboardOwner(
        pane.id,
        tabID: creation.targetTabID,
        context: creation.actionContext,
        reason: .paneFocusAction
      )
      return .succeeded
    case .unavailable(let reason):
      return .unavailable(
        ActionUnavailable(reason: "SSH pane is unavailable.", diagnosticCode: reason))
    case .rejected(let reason):
      return .unavailable(
        ActionUnavailable(reason: "SSH pane layout was rejected.", diagnosticCode: reason))
    }
  }
  private static func createSSHPaneWithoutSurface(
    _ creation: SSHPaneCreationContext
  ) -> SSHPaneCreationResult {
    switch creation.store.createSSHTerminalPane(
      launchIdentity: creation.identity,
      in: creation.targetTabID
    ) {
    case .created(let paneContentID):
      if let tab = creation.store.tabs.first(where: { $0.id == creation.targetTabID }),
        let pane = tab.paneContents.first(where: { $0.id == paneContentID })
      {
        creation.terminal.bootstrap.prepare(pane, in: tab.id)
        _ = creation.foundation.runtimeReference.runtime?.focusPaneKeyboardOwner(
          paneContentID,
          tabID: creation.targetTabID,
          context: creation.actionContext,
          reason: .paneFocusAction
        )
      }
      return .succeeded
    case .tabNotFound:
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab is no longer available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    case .layoutRejected(let reason):
      return .unavailable(
        ActionUnavailable(reason: "SSH pane layout was rejected.", diagnosticCode: reason))
    }
  }
  private struct SSHPaneCreationContext {
    let identity: SSHPaneLaunchIdentity
    let actionContext: ActionContextSnapshot
    let store: WorkspaceTabStore
    let targetTabID: WorkspaceTabID
    let foundation: RuntimeLaunchFoundationAssembly
    let terminal: TerminalRuntimeCompositionAssembly
  }
}
extension CommandRoutingLaunchBootstrap {
  static func makeLateHandlers(
    foundation: RuntimeLaunchFoundationAssembly,
    browser: BrowserRuntimeAssembly
  ) -> RuntimeLaunchLateActionHandlerAssembly {
    RuntimeLaunchLateActionHandlerAssembly(
      nvimActions: makeNvimActions(runtimeReference: foundation.runtimeReference),
      browserActions: makeBrowserActions(
        foundation: foundation,
        browser: browser
      )
    )
  }
  private static func makeNvimActions(
    runtimeReference: RuntimeReference
  ) -> NvimActionHandlers {
    NvimActionHandlers(
      openFileAvailability: { request, context in
        guard Thread.isMainThread else {
          return .unavailable(
            ActionUnavailable(
              reason: "Nvim action must run on the main thread.",
              diagnosticCode: "nvim_off_main_thread"
            ))
        }
        return MainActor.assumeIsolated {
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(nvimUnavailable("nvim_instance_missing"))
          }
          return runtime.nvimOpenFileAvailability(request, context: context)
        }
      },
      openFile: { request, context in
        guard Thread.isMainThread else {
          return .failed(nvimFailure("tool.nvim.open_file", code: "nvim_off_main_thread"))
        }
        return MainActor.assumeIsolated {
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(nvimUnavailable("nvim_instance_missing"))
          }
          return runtime.openFileInRegisteredNvim(request, context: context)
        }
      },
      openFileInIbudoAvailability: { _, context in
        guard Thread.isMainThread else {
          return .unavailable(
            ActionUnavailable(
              reason: "Nvim action must run on the main thread.",
              diagnosticCode: "nvim_off_main_thread"
            ))
        }
        return MainActor.assumeIsolated {
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(nvimUnavailable("nvim_instance_missing"))
          }
          return runtime.nvimOpenFileInIbudoAvailability(context: context)
        }
      },
      openFileInIbudo: { request, context in
        guard Thread.isMainThread else {
          return .failed(nvimFailure("tool.nvim.open_file_in_ibudo", code: "nvim_off_main_thread"))
        }
        return MainActor.assumeIsolated {
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(nvimUnavailable("nvim_instance_missing"))
          }
          return runtime.openFilePreviewFromRegisteredNvim(request, context: context)
        }
      },
      addComment: { request, context in
        guard Thread.isMainThread else {
          return .failed(nvimFailure("tool.nvim.add_comment", code: "nvim_off_main_thread"))
        }
        return MainActor.assumeIsolated {
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(nvimUnavailable("nvim_instance_missing"))
          }
          let result = runtime.terminalToolRuntimeCoordinator.addCommentFromRegisteredNvim(request, context: context)
          if case .succeeded = result { runtime.workspaceProjectionInvalidationObserver?() }
          return result
        }
      }
    )
  }
  private static func makeBrowserActions(
    foundation: RuntimeLaunchFoundationAssembly,
    browser: BrowserRuntimeAssembly
  ) -> BrowserActionHandlers {
    let runtimeReference = foundation.runtimeReference
    let workspaceStore = foundation.workspaceStore
    let surfaceRegistry = foundation.surfaceRegistry
    let persistenceReference = foundation.persistenceSchedulingReference
    return BrowserActionHandlers(
      openURL: { request, context in
        let actions = BrowserOpenURLRuntimeActions(
          workspaceStore: workspaceStore(),
          surfaceForTab: surfaceRegistry.surface(for:),
          runtimeStore: browser.runtimeStore,
          externalOpener: browser.externalURLOpener.open,
          searchEngine: browser.searchEngine,
          focusPane: { paneID, tabID, actionContext in
            _ = runtimeReference.runtime?.focusPaneKeyboardOwner(
              paneID,
              tabID: tabID,
              context: actionContext,
              reason: .paneFocusAction
            )
          },
          scheduleReconcile: {
            runtimeReference.runtime?.scheduleBrowserRuntimeReconcile()
              ?? browser.runtimeStore.reconcile(
                livePaneContentIDs: liveBrowserPaneContentIDs(in: workspaceStore())
              )
          },
          scheduleSessionPersistence: { reason in
            persistenceReference.coordinator?.scheduleDebouncedWrite(reason: reason)
          }
        )
        return actions.openURL(request, context: context)
      },
      paneActionAvailability: { request, context in
        guard Thread.isMainThread else {
          return .unavailable(
            ActionUnavailable(
              reason: "Browser action availability requires the main thread.",
              diagnosticCode: "browser_off_main_thread"))
        }
        return MainActor.assumeIsolated {
          BrowserPaneRuntimeActions(
            workspaceStore: workspaceStore(),
            runtimeStore: browser.runtimeStore,
            copyToPasteboard: browser.pasteboardCopyResult,
            externalOpener: browser.externalURLOpener.open,
            surfaceForTab: surfaceRegistry.surface(for:),
            focusPane: { paneID, tabID, actionContext in
              runtimeReference.runtime?.focusPaneKeyboardOwner(
                paneID, tabID: tabID, context: actionContext, reason: .paneFocusAction)
                ?? .unavailable(
                  ActionUnavailable(
                    reason: "Browser pane focus is unavailable.",
                    diagnosticCode: "pane_focus_target_missing"))
            },
            webViewMatchesWindow: { handle, windowID in
              browser.addressFocusRegistry.matches(
                handle.webView.hostView.window, intendedWindowID: windowID)
            },
            addressFocusRegistry: browser.addressFocusRegistry
          ).availability(request, context: context)
        }
      },
      paneAction: { request, context in
        BrowserPaneRuntimeActions(
          workspaceStore: workspaceStore(),
          runtimeStore: browser.runtimeStore,
          copyToPasteboard: browser.pasteboardCopyResult,
          externalOpener: browser.externalURLOpener.open,
          surfaceForTab: surfaceRegistry.surface(for:),
          focusPane: { paneID, tabID, actionContext in
            runtimeReference.runtime?.focusPaneKeyboardOwner(
              paneID, tabID: tabID, context: actionContext, reason: .paneFocusAction)
              ?? .unavailable(
                ActionUnavailable(
                  reason: "Browser pane focus is unavailable.",
                  diagnosticCode: "pane_focus_target_missing"))
          },
          webViewMatchesWindow: { handle, windowID in
            browser.addressFocusRegistry.matches(
              handle.webView.hostView.window, intendedWindowID: windowID)
          },
          addressFocusRegistry: browser.addressFocusRegistry
        ).perform(request, context: context)
      }
    )
  }
  private nonisolated static func runOnMainActor(
    _ operation: @escaping @MainActor @Sendable () -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(operation)
    } else {
      Task { @MainActor in operation() }
    }
  }
  private nonisolated static func snippetPasteResult(
    from result: TerminalPasteDeliveryResult
  ) -> SnippetPasteResult {
    switch result {
    case .delivered:
      return .succeeded
    case .unavailable(_, let reason, let code):
      return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
    case .failed(_, let message, let code):
      return .failed(
        ActionDispatchFailure(
          message: message,
          diagnostic: ActionDispatchDiagnostic(
            actionID: "snippet.paste",
            domain: .terminal,
            severity: .error,
            recovery: .retryable,
            message: message,
            diagnosticCode: code
          )
        ))
    }
  }
  private static func liveBrowserPaneContentIDs(in store: WorkspaceStore) -> Set<PaneContentID> {
    Set(
      store.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { $0.kind == .browser ? $0.id : nil }
        }
      })
  }
  private nonisolated static func nvimMessage(_ code: String) -> String {
    switch code {
    case NvimTerminalContextDiagnosticCode.instanceStale.rawValue:
      return "Nvim instance is stale."
    case NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue:
      return "Nvim file path is outside the trusted context."
    case NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue:
      return "Nvim RPC is unavailable."
    case NvimTerminalContextDiagnosticCode.rpcRejected.rawValue:
      return "Nvim rejected the file open request."
    case "nvim_rpc_timeout":
      return "Nvim RPC timed out."
    case "invalid_nvim_open_mode":
      return "Nvim open mode is invalid."
    case "invalid_nvim_path":
      return "Nvim file path is invalid."
    default:
      return "Nvim instance is unavailable."
    }
  }
  private nonisolated static func nvimUnavailable(_ code: String) -> ActionUnavailable {
    ActionUnavailable(reason: nvimMessage(code), diagnosticCode: code)
  }
  private nonisolated static func nvimFailure(
    _ actionID: ActionID,
    code: String
  ) -> ActionDispatchFailure {
    let message = nvimMessage(code)
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: code
      )
    )
  }
}
@MainActor
struct RuntimeLaunchLateActionHandlerAssembly {
  let nvimActions: NvimActionHandlers
  let browserActions: BrowserActionHandlers
}
