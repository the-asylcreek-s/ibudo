import Bonsplit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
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
      terminal: terminal
    )
    return RuntimeLaunchEarlyActionHandlerAssembly(
      snippetActions: snippetActions,
      sshActions: sshActions,
      workspaceTabStore: workspaceTabStore
    )
  }
  private static func makeSSHActions(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly
  ) -> SSHActionHandlers {
    let importOpenSSHConfig = inputs.presentation.importOpenSSHConfig
    let profileActions =
      inputs.ssh.profileActions
      ?? SSHProfileActionHandlers(
        resumePendingMutation: inputs.ssh.resumePendingMutation,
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
    let transfers = TransferActionRuntime(runtime: foundation.runtimeReference)
    return SSHActionHandlers(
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
      startTransfer: transfers.start,
      cancelTransfer: transfers.cancel,
      transferStatus: transfers.status,
      previewOpenSSHImport: inputs.presentation.sshImportCoordinator?.previewAction,
      applyOpenSSHImport: inputs.presentation.sshImportCoordinator?.applyAction,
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
      uploadFilesAvailability: { request, context in
        guard Thread.isMainThread else { return .unavailable(uploadFilesUnavailable) }
        return MainActor.assumeIsolated {
          foundation.runtimeReference.runtime?.prepareUploadPicker(request, context: context) == nil
            ? .unavailable(uploadFilesUnavailable) : .available
        }
      },
      uploadFiles: { request, context, _ in
        guard Thread.isMainThread else { return .unavailable(uploadFilesUnavailable) }
        return MainActor.assumeIsolated {
          guard let present = foundation.runtimeReference.runtime?.prepareUploadPicker(
            request, context: context)
          else { return .unavailable(uploadFilesUnavailable) }
          present()
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      },
      profileActions: profileActions,
      secretInsertionActions: secretInsertionActions,
      connectProfileAsync: { profileID, revision, context in
        guard let runtime = foundation.runtimeReference.runtime else {
          return .unavailable(
            ActionUnavailable(
              reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
        }
        return await runtime.sshProfileConnector(refreshProfiles: inputs.ssh.refreshProfiles)
          .connect(profileID: profileID, expectedRevision: revision, context: context)
      }
    )
  }

  nonisolated static let uploadFilesUnavailable = ActionUnavailable(
    reason: "The requested copy endpoint is unavailable.",
    diagnosticCode: "copy_picker_endpoint_unavailable"
  )

  nonisolated static let remoteHelperRetryUnavailable = ActionUnavailable(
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
          let paneID: String?
          if case .string(let value) = request.payload["pane_id"] { paneID = value } else { paneID = nil }
          return runtime.nvimToolOpenFileAvailability(paneID: paneID, context: context)
        }
      },
      // Opening reads the pane's tools from the server, so only the async handler does it.
      openFile: { _, _ in
        .unavailable(nvimUnavailable("nvim_instance_missing"))
      },
      openFileAsync: { request, context in
        guard let runtime = await MainActor.run(body: { runtimeReference.runtime }) else {
          return .unavailable(nvimUnavailable("nvim_instance_missing"))
        }
        return await runtime.openFileInNvimTool(request, context: context)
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
          return runtime.nvimToolOpenInIbudoAvailability(context: context)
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
          return runtime.openFilePreviewFromNvimTool(request, context: context)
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
    let persistence = foundation.persistenceSchedulingReference
    return makeBrowserActions(
      browser: browser, workspaceStore: workspaceStore, surfaceRegistry: foundation.surfaceRegistry,
      focusPane: { paneID, tabID, context in
        runtimeReference.runtime?.focusPaneKeyboardOwner(
          paneID, tabID: tabID, context: context, reason: .paneFocusAction)
          ?? .unavailable(
            ActionUnavailable(
              reason: "Browser pane focus is unavailable.",
              diagnosticCode: "pane_focus_target_missing"))
      },
      scheduleReconcile: {
        runtimeReference.runtime?.scheduleBrowserRuntimeReconcile()
          ?? browser.runtimeStore.reconcile(
            livePaneContentIDs: liveBrowserPaneContentIDs(in: workspaceStore())
          )
      },
      paneOpener: { runtimeReference.runtime?.browserPaneOpener() },
      unbindSSHPane: { paneID, sshPaneID in
        runtimeReference.runtime?.activeLoopbackRelay?.closeSSHPane(sshPaneID.rawValue)
        SharedPaneFieldSender(commands: { runtimeReference.runtime?.browserSessionCommands })
          .unbindSSHPane(for: paneID)
      },
      searchEngine: {
        runtimeReference.runtime?.settingsConfiguration?.current.config.browser.defaultSearchEngine
          ?? browser.searchEngine()
      })
  }

  static func makeBrowserActions(
    browser: BrowserRuntimeAssembly,
    workspaceStore: @escaping @MainActor @Sendable () -> WorkspaceStore,
    surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    focusPane: @escaping @MainActor @Sendable (
      PaneContentID, WorkspaceTabID, ActionContextSnapshot
    ) -> ActionDispatchResult,
    scheduleReconcile: @escaping @MainActor @Sendable () -> Void,
    paneOpener: @escaping @MainActor @Sendable () -> BrowserPaneOpener?,
    unbindSSHPane: @escaping @MainActor @Sendable (PaneContentID, PaneContentID) -> Void,
    searchEngine: @escaping @MainActor @Sendable () -> BrowserSearchEngine
  ) -> BrowserActionHandlers {
    let paneActions: @MainActor @Sendable () -> BrowserPaneRuntimeActions = {
      BrowserPaneRuntimeActions(
        workspaceStore: workspaceStore(),
        runtimeStore: browser.runtimeStore,
        copyToPasteboard: browser.pasteboardCopyResult,
        externalOpener: browser.externalURLOpener.open,
        surfaceForTab: surfaceRegistry.surface(for:),
        focusPane: focusPane,
        webViewMatchesWindow: { handle, windowID in
          browser.addressFocusRegistry.matches(
            handle.webView.hostView.window, intendedWindowID: windowID)
        },
        addressFocusRegistry: browser.addressFocusRegistry)
    }
    let openActions: @MainActor @Sendable () -> BrowserOpenURLRuntimeActions = {
      BrowserOpenURLRuntimeActions(
        workspaceStore: workspaceStore(),
        surfaceForTab: surfaceRegistry.surface(for:),
        runtimeStore: browser.runtimeStore,
        externalOpener: browser.externalURLOpener.open,
        searchEngine: searchEngine,
        focusPane: { paneID, tabID, context in _ = focusPane(paneID, tabID, context) },
        scheduleReconcile: scheduleReconcile,
        paneOpener: paneOpener,
        unbindSSHPane: unbindSSHPane)
    }
    return BrowserActionHandlers(
      openURL: { request, context in openActions().openURL(request, context: context) },
      openURLAsync: { request, context in await openActions().openURLAsync(request, context: context) },
      paneActionAvailability: { request, context in
        guard Thread.isMainThread else {
          return .unavailable(
            ActionUnavailable(
              reason: "Browser action availability requires the main thread.",
              diagnosticCode: "browser_off_main_thread"))
        }
        return MainActor.assumeIsolated { paneActions().availability(request, context: context) }
      },
      paneAction: { request, context in paneActions().perform(request, context: context) })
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
