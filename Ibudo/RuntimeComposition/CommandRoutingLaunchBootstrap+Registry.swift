import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices

@MainActor
private struct RuntimeLaunchRegistryDependencies {
  let inputs: RuntimeLaunchInputs
  let foundation: RuntimeLaunchFoundationAssembly
  let terminal: TerminalRuntimeCompositionAssembly
  let earlyHandlers: RuntimeLaunchEarlyActionHandlerAssembly
  let fileActions: RuntimeLaunchFileActionAssembly
  let lateHandlers: RuntimeLaunchLateActionHandlerAssembly
}
@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeActions(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly,
    filesRuntime: FilesRuntimeAssembly,
    browser: BrowserRuntimeAssembly
  ) throws -> CommandRoutingLaunchActionAssembly {
    let earlyHandlers = makeEarlyHandlers(
      inputs: inputs,
      foundation: foundation,
      terminal: terminal
    )
    let fileActions = makeFileActions(
      inputs: inputs,
      foundation: foundation,
      filesRuntime: filesRuntime,
      earlyHandlers: earlyHandlers
    )
    let lateHandlers = makeLateHandlers(
      foundation: foundation,
      browser: browser
    )
    let registryAssembly = try makeRegistry(
      RuntimeLaunchRegistryDependencies(
        inputs: inputs,
        foundation: foundation,
        terminal: terminal,
        earlyHandlers: earlyHandlers,
        fileActions: fileActions,
        lateHandlers: lateHandlers
      )
    )
    return CommandRoutingLaunchActionAssembly(
      registryAssembly: registryAssembly,
      earlyHandlers: earlyHandlers,
      fileActions: fileActions
    )
  }

  private static func makeRegistry(
    _ dependencies: RuntimeLaunchRegistryDependencies
  ) throws -> RuntimeLaunchRegistryAssembly {
    try RegistryBuilder(dependencies: dependencies).makeAssembly()
  }

  @MainActor
  private struct RegistryBuilder {
    let dependencies: RuntimeLaunchRegistryDependencies

    private var foundation: RuntimeLaunchFoundationAssembly { dependencies.foundation }
    private var terminal: TerminalRuntimeCompositionAssembly { dependencies.terminal }

    func makeAssembly() throws -> RuntimeLaunchRegistryAssembly {
      let focusTabActionContextProvider = FocusTabActionContextProvider()
      let registry = try ActionRegistry.builtIns(
        shellActions: foundation.shellActions,
        remoteToolDescriptors: RemoteToolActions.descriptors(
          paneKinds: [.terminal, .sshTerminal],
          scopeFields: Dictionary(uniqueKeysWithValues: ForwardedToolsRuntime.scopeFields.map {
            ($0, ActionPayloadField(.string, required: false))
          })
        ) { [reference = foundation.runtimeReference, registry = terminal.registryAssembly.registry]
          request, action in
          if request.payload["tool_binding_id"] != nil {
            guard let tools = reference.runtime?.ordinaryTerminalTools else {
              throw RemoteToolBridgeError.unavailable
            }
            try await tools.perform(request, action: action)
          } else {
            try await registry.performRemoteToolAction(action)
          }
        },
        workspaceActions: makeWorkspaceActions(),
        workspaceTabActions: makeWorkspaceTabActions(),
        paneActions: makePaneActions(),
        composerActions: makeComposerActions(),
        terminalConfigActions: terminal.configActions,
        inputActions: makeInputActions(),
        sshActions: dependencies.earlyHandlers.sshActions,
        browserActions: dependencies.lateHandlers.browserActions,
        filePreviewActions: dependencies.fileActions.previewActions,
        fileTreeActions: dependencies.fileActions.treeActions,
        fileSearchDiagnosticActions: dependencies.fileActions.searchDiagnosticActions,
        nvimActions: dependencies.lateHandlers.nvimActions,
        tmuxActions: makeTmuxActions(),
        gitActions: makeGitActions(),
        gitBranchActions: makeGitBranchActions(),
        remoteSyncActions: makeGitRemoteSyncActions(),
        gitHubActions: makeGitHubActions(),
        diffPaneActions: makeDiffPaneActions(),
        sessionRestoreDiagnosticActions: makeSessionRestoreDiagnosticActions(),
        snippetActions: dependencies.earlyHandlers.snippetActions
      )
      return RuntimeLaunchRegistryAssembly(
        registry: registry,
        focusTabActionContextProvider: focusTabActionContextProvider
      )
    }

    private func makeWorkspaceActions() -> WorkspaceActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return .runtimeBacked(
        runtimeProvider: { runtimeReference.runtime }, creator: makeSessionCreator(),
        closer: makePaneCloser())
    }

    private func makeWorkspaceTabActions() -> WorkspaceTabActionHandlers {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let workspaceTabStoreForContext = dependencies.earlyHandlers.workspaceTabStore
      let runtimeReference = foundation.runtimeReference
      return .storeBacked(
        storeProvider: { resolvedWorkspaceStore().selectedTabStore },
        storeProviderForContext: workspaceTabStoreForContext,
        focusPaneKeyboardOwner: { tabID, paneID, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "Focus transition coordinator is unavailable.",
                diagnosticCode: "missing_focus_transition_coordinator"
              ))
          }
          defer { runtime.workspaceProjectionInvalidationObserver?() }
          return runtime.focusPaneKeyboardOwner(
            paneID,
            tabID: tabID,
            context: context,
            reason: .paneFocusAction,
            scheduleFileWatchReconcile: false
          )
        },
        onFilesSidebarShown: { _, _ in
          runtimeReference.runtime?.scheduleFileTreeRuntimeReconcile()
        },
        onSidebarChanged: { _, _ in
          runtimeReference.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
        },
        closer: makePaneCloser(),
        creator: makeSessionCreator(),
        reorderReporter: WorkspaceTabReorderReporter(
          traceRecorder: foundation.traceRecorder, activityStore: foundation.activityEventStore),
        titleOrderSender: {
          TitleOrderCommand.sender(
            for: runtimeReference.runtime?.sessionPersistenceCoordinator?.serverSessionPersistence?
              .sessionCommands)
        }
      )
    }

    /// The owner sends a close to its own server, as a viewer sends it to the one it forwards to.
    private func makePaneCloser() -> PaneCloser {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let runtimeReference = foundation.runtimeReference
      return PaneCloser(
        sender: {
          let runtime = runtimeReference.runtime
          return PaneCloser.sender(
            for: runtime?.sessionCommandsForTesting
              ?? runtime?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
        },
        isPresent: { PaneCloser.isPresent($0, in: resolvedWorkspaceStore()) },
        sshScope: { PaneCloser.sshScope($0, in: resolvedWorkspaceStore()) })
    }

    /// The owner sends a create to its own server, as a viewer sends it to the one it forwards to.
    private func makeSessionCreator() -> SessionCreator {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let runtimeReference = foundation.runtimeReference
      return SessionCreator(
        sender: {
          let runtime = runtimeReference.runtime
          return SessionCreator.sender(
            for: runtime?.sessionCommandsForTesting
              ?? runtime?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
        },
        store: { resolvedWorkspaceStore() })
    }

    private func makePaneActions() -> PaneActionHandlers {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let workspaceTabStoreForContext = dependencies.earlyHandlers.workspaceTabStore
      let terminalRuntimeBootstrap = terminal.bootstrap
      let terminalRuntimeRegistry = terminal.registryAssembly.registry
      let runtimeTraceRecorder = foundation.traceRecorder
      let runtimeReference = foundation.runtimeReference
      let bonsplitWorkspaceTabSurfaceRegistry = foundation.surfaceRegistry
      let lastPaneExitPolicy =
        dependencies.inputs.core.configuration?.config.terminal
        .whenLastPaneExits ?? .default
      return .storeBacked(
        storeProvider: { resolvedWorkspaceStore().selectedTabStore },
        storeProviderForContext: workspaceTabStoreForContext,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        runtimeTraceRecorder: runtimeTraceRecorder,
        lastPaneExitPolicy: lastPaneExitPolicy,
        claimPaneKeyboardFocus: { tabID, paneID, context, reason in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "Pane focus runtime is unavailable.",
                diagnosticCode: "missing_focus_transition_coordinator"
              ))
          }
          return runtime.focusPaneKeyboardOwner(
            paneID,
            tabID: tabID,
            context: context,
            reason: reason,
            scheduleFileWatchReconcile: false
          )
        },
        closer: makePaneCloser(),
        creation: PaneCreation(
          sender: {
            let runtime = runtimeReference.runtime
            return PaneCreation.sender(
              for: runtime?.sessionCommandsForTesting
                ?? runtime?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
          },
          focusGuard: { tabID in
            runtimeReference.runtime?.terminalLinkFocusGuard(in: tabID) ?? { false }
          }),
        arrangement: PaneArrangement.owner { runtimeReference.runtime },
        titleOrderSender: {
          let runtime = runtimeReference.runtime
          return TitleOrderCommand.sender(
            for: runtime?.sessionCommandsForTesting
              ?? runtime?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
        },
        surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
      )
    }

    private func makeComposerActions() -> ComposerActionHandlers {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let workspaceTabStoreForContext = dependencies.earlyHandlers.workspaceTabStore
      let terminalRuntimeRegistry = terminal.registryAssembly.registry
      let runtimeTraceRecorder = foundation.traceRecorder
      let runtimeReference = foundation.runtimeReference
      var actions = ComposerActionHandlers.storeBacked(
        storeProvider: { resolvedWorkspaceStore().selectedTabStore },
        storeProviderForContext: workspaceTabStoreForContext,
        storeProviderForTabID: { tabID in
          resolvedWorkspaceStore().workspace(containingTabID: tabID)?.tabStore
        },
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        runtimeTraceRecorder: runtimeTraceRecorder,
        refreshActionProjection: {
          runtimeReference.runtime?.refreshActionContextProjection(
            refreshingCommandPaletteContext: true
          )
        },
        commentObserver: { runtimeReference.runtime?.composerCommentObserver },
        claimComposerFocus: { tabID, context, reason in
          guard let runtime = runtimeReference.runtime else {
            return nil
          }
          return runtime.focusTransitionCoordinator.beginRestorableFocusClaimAndClaimOwner(
            .composer,
            context: runtime.actionContext(
              tabID: tabID,
              focusedWindowID: context.focusedWindowID
            ) ?? context,
            reason: reason
          )
        },
        finishComposerFocusRestoration: { _, handle, reason in
          runtimeReference.runtime?.focusTransitionCoordinator
            .finishRestorableFocusClaimAsFocusClaim(handle, reason: reason) == true
        },
        focusPaneKeyboardOwner: { tabID, paneID, context, reason in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "Focus transition coordinator is unavailable.",
                diagnosticCode: "missing_focus_transition_coordinator"
              ))
          }
          return runtime.focusPaneKeyboardOwner(
            paneID,
            tabID: tabID,
            context: context,
            reason: reason
          )
        }
      )
      actions.comments = .runtimeBacked(runtimeReference: runtimeReference)
      return actions
    }

    private func makeInputActions() -> InputSendKeyActionHandlers {
      let inputKeyDeliveryService =
        terminal.registryAssembly.inputKeyDeliveryService
      return InputSendKeyActionHandlers(
        availability: { request, context in
          guard Thread.isMainThread else {
            return .unavailable(
              ActionUnavailable(
                reason: "Key input delivery is unavailable.",
                diagnosticCode: "input_key_off_main_thread"
              )
            )
          }
          return MainActor.assumeIsolated {
            inputKeyDeliveryService.availability(request, context: context)
          }
        },
        sendKey: { request, context in
          guard Thread.isMainThread else {
            return .failed(
              inputKeyDeliveryFailure(
                "Key input delivery is unavailable.",
                diagnosticCode: "input_key_off_main_thread"
              )
            )
          }
          return MainActor.assumeIsolated {
            inputKeyDeliveryService.sendKey(request, context: context)
          }
        }
      )
    }

    private func makeTmuxActions() -> TmuxActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return TmuxActionHandlers(
        selectSession: { request, context in
          guard Thread.isMainThread else {
            return .failed(
              tmuxActionFailure(
                "tool.tmux.select_session",
                diagnosticCode: "tmux_off_main_thread"
              )
            )
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeReference.runtime else {
              return .unavailable(tmuxActionUnavailable("tmux_runtime_missing"))
            }
            return runtime.selectTmuxSession(request, context: context)
          }
        },
        selectWindow: { request, context in
          guard Thread.isMainThread else {
            return .failed(
              tmuxActionFailure(
                "tool.tmux.select_window",
                diagnosticCode: "tmux_off_main_thread"
              )
            )
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeReference.runtime else {
              return .unavailable(tmuxActionUnavailable("tmux_runtime_missing"))
            }
            return runtime.selectTmuxWindow(request, context: context)
          }
        },
        selectPane: { request, context in
          guard Thread.isMainThread else {
            return .failed(
              tmuxActionFailure(
                "tool.tmux.select_pane",
                diagnosticCode: "tmux_off_main_thread"
              )
            )
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeReference.runtime else {
              return .unavailable(tmuxActionUnavailable("tmux_runtime_missing"))
            }
            return runtime.selectTmuxPane(request, context: context)
          }
        }
      )
    }

    private func makeGitActions() -> GitActionHandlers {
      let reference = foundation.runtimeReference
      return .make(
        store: { reference.runtime?.gitFocusedRepoRuntimeStore },
        openDiffPane: { context, target in
          reference.runtime?.openDiffPaneFromFocusedGitContext(
            actionContext: context, selectedFile: target.path)
            ?? .unavailable(GitActionHandlers.unavailableRuntime())
        },
        openDiffPaneAsync: { context, target in
          await reference.runtime?.openDiffPaneFromFocusedGitContextAsync(
            actionContext: context, selectedFile: target.path)
            ?? .unavailable(GitActionHandlers.unavailableRuntime())
        },
        openNativeDiff: { context, targetID, stash in
          await reference.runtime?.openNativeGitDiff(
            actionContext: context, targetID: targetID, stash: stash)
            ?? .unavailable(GitActionHandlers.unavailableRuntime())
        })
    }

    private func makeGitBranchActions() -> GitBranchActionHandlers {
      let reference = foundation.runtimeReference
      return .make { reference.runtime?.gitFocusedRepoRuntimeStore }
    }

    private func makeGitRemoteSyncActions() -> GitRemoteSyncActionHandlers {
      let reference = foundation.runtimeReference
      return .make { reference.runtime?.gitRuntimeCoordinator }
    }

    private func makeGitHubActions() -> GitHubActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return CommandRoutingLaunchBootstrap.gitHubActions { _, _ in
        runtimeReference.runtime?.gitHubWorkflowCoordinator
      }
    }

    private func makeDiffPaneActions() -> DiffPaneActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return DiffPaneActionHandlers(
        availability: { paneID, kind in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(DiffPaneActionHandlers.missingRuntime())
          }
          return runtime.diffPaneActionAvailability(kind, paneID: paneID)
        },
        dispatch: { paneID, action in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(DiffPaneActionHandlers.missingRuntime())
          }
          return runtime.dispatchDiffPaneAction(action, paneID: paneID)
        })
    }

    private func makeSessionRestoreDiagnosticActions()
      -> SessionRestoreDiagnosticActionHandlers
    {
      let persistenceDiagnosticReference = foundation.persistenceDiagnosticReference
      if dependencies.inputs.persistence.serverSessionPersistence != nil {
        return SessionRestoreDiagnosticActionHandlers(
          resetSessionRestore: { request, _, _ in
            sessionRestoreResetFailure(
              actionID: request.id, message: "Run reset through the async action dispatcher.",
              diagnosticCode: "session_restore_reset_requires_async_dispatch")
          },
          resetAsync: { request, _, confirmation, _ in
            guard let coordinator = persistenceDiagnosticReference.coordinator else {
              return sessionRestoreResetFailure(
                actionID: request.id, message: "Session restore diagnostics are not available yet.",
                diagnosticCode: "missing_session_restore_diagnostics")
            }
            return await SessionRestoreDiagnosticActionHandlers.resetServer(
              request, confirmation: confirmation, coordinator: coordinator)
          })
      }
      return SessionRestoreDiagnosticActionHandlers(
        resetSessionRestore: { request, context, confirmation in
          guard Thread.isMainThread else {
            return sessionRestoreResetFailure(
              actionID: request.id,
              message: "Session restore reset must run on the main thread.",
              diagnosticCode: "session_restore_reset_off_main_thread"
            )
          }
          return MainActor.assumeIsolated {
            guard let coordinator = persistenceDiagnosticReference.coordinator else {
              return sessionRestoreResetFailure(
                actionID: request.id,
                message: "Session restore diagnostics are not available yet.",
                diagnosticCode: "missing_session_restore_diagnostics"
              )
            }
            return SessionRestoreDiagnosticActionHandlers.coordinatorBacked(coordinator)
              .resetSessionRestore(request, context, confirmation)
          }
        }
      )
    }
  }
}

extension CommandRoutingLaunchBootstrap {
  fileprivate nonisolated static func inputKeyDeliveryFailure(
    _ message: String,
    diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: "input.send_key",
        domain: .system,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }

  fileprivate nonisolated static func tmuxActionUnavailable(_ code: String) -> ActionUnavailable {
    ActionUnavailable(reason: tmuxMessage(code), diagnosticCode: code)
  }

  fileprivate nonisolated static func tmuxActionFailure(
    _ actionID: ActionID,
    diagnosticCode: String,
    message: String? = nil
  ) -> ActionDispatchFailure {
    let message = message ?? tmuxMessage(diagnosticCode)
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }

  fileprivate nonisolated static func sessionRestoreResetFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .storage,
          severity: .error,
          recovery: .retryable,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }

  fileprivate nonisolated static func tmuxMessage(_ code: String) -> String {
    switch code {
    case "tmux_runtime_missing":
      return "Tmux runtime is not available."
    case "tmux_off_main_thread":
      return "Tmux action was invoked off the main thread."
    default:
      return "Tmux action failed."
    }
  }
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static let forwardedBrowserMethods = ServerSessionService.methods
  static let forwardedManagedSSHMethods = ServerSessionService.methods
    .union(ForwardedWorkspacePanels.sshExchangeMethods)
    .union([
      "ssh.profiles.read", "ssh.connections.list", "changes.wait", "ssh.tools.read",
    ])

  static func forwardedPaneMethods(for actionID: ActionID) -> Set<String> {
    if actionID == "ssh.connect_profile" { return forwardedManagedSSHMethods }
    if actionID.rawValue.hasPrefix("browser.") { return forwardedBrowserMethods }
    if actionID.rawValue.hasPrefix("composer.") { return ServerComposerService.methods }
    return []
  }

  private static func gitHubActions(
    _ coordinator: @escaping @MainActor @Sendable (ActionID, ActionContextSnapshot)
      -> GitHubWorkflowCoordinator?
  ) -> GitHubActionHandlers {
    return GitHubActionHandlers(
      availability: { request, context in
        guard Thread.isMainThread else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return MainActor.assumeIsolated {
          coordinator(request.id, context)?.availability(
            request, context: context)
            ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
      },
      refreshPullRequests: { targetID, context in
        guard let workflow = coordinator("github.refresh_pull_requests", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.refresh(targetID: targetID)
      },
      selectPullRequestList: { targetID, filter, currentBranch, context in
        guard let workflow = coordinator("github.select_pull_request_list", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.selectPullRequestList(
          targetID: targetID, filter: filter, showsCurrentBranch: currentBranch)
      },
      openCreatePullRequestModal: { targetID, context in
        coordinator("github.open_create_pull_request_modal", context)?.openCreatePullRequest(
          targetID: targetID, context: context)
          ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
      },
      createPullRequest: { targetID, formID, context in
        guard let workflow = coordinator("github.create_pull_request", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.createPullRequest(
          targetID: targetID, formID: formID)
      },
      openPullRequest: { targetID, destination, context in
        coordinator("github.open_pull_request", context)?.openPullRequest(
          targetID: targetID, destination: destination)
          ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
      },
      copyPullRequestURL: { targetID, context in
        coordinator("github.copy_pull_request_url", context)?.copyPullRequestURL(
          targetID: targetID)
          ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
      },
      checkoutPullRequest: { targetID, confirmation, context in
        guard let workflow = coordinator("github.checkout_pull_request", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.checkoutPullRequest(
          targetID: targetID, confirmation: confirmation, context: context)
      },
      cancelCheckout: { targetID, context in
        await coordinator("github.cancel_checkout", context)?.cancelCheckout(
          targetID: targetID)
          ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
      },
      closePullRequest: { targetID, confirmation, context in
        guard let workflow = coordinator("github.close_pull_request", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.closePullRequest(
          targetID: targetID, confirmation: confirmation, context: context)
      },
      openMergePullRequestModal: { targetID, context in
        guard let workflow = coordinator("github.open_merge_pull_request_modal", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.openMergePullRequest(
          targetID: targetID, context: context)
      },
      mergePullRequest: { targetID, formID, confirmation, context in
        guard let workflow = coordinator("github.merge_pull_request", context) else {
          return .unavailable(GitHubActionHandlers.unavailableRuntime())
        }
        return await workflow.mergePullRequest(
          targetID: targetID, formID: formID, confirmation: confirmation,
          context: context)
      })
  }

  static func makeForwardedRegistry(
    for graph: ForwardedWorkspaceGraph, trace: RuntimeTraceRecorder
  ) throws -> ActionRegistry {
    let workspaceHandler: ActionHandler = { [weak graph] request, context, confirmation in
      MainActor.assumeIsolated {
        graph?.performWorkspaceAction(request, context: context)
          ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      }
    }
    let workspaceRename = TitleOrderCommand.handlers(
      prepare: { [weak graph] request, context in
        graph?.prepareWorkspaceRename(request, context: context)
          ?? .refused(.unavailable(ForwardedWorkspaceGraph.offlineAction))
      },
      sender: { [weak graph] in TitleOrderCommand.sender(for: graph?.sessionWriter.sessionCommands) })
    let store = graph.workspaceStore
    let selectedStore: @MainActor () -> WorkspaceTabStore = { store.selectedTabStore }
    let targetStore: WorkspaceTabStoreForActionContextProvider = { context in
      context.workspaceTab.flatMap { store.workspace(containingTabID: $0.id)?.tabStore }
    }
    let bootstrap = graph.terminalBootstrap
    let registry = graph.terminalRuntimeRegistry
    let keys = InputKeyDeliveryService(terminalRuntimeRegistry: registry)
    let inputActions = InputSendKeyActionHandlers(
      availability: { request, context in
        MainActor.assumeIsolated { keys.availability(request, context: context) }
      },
      sendKey: { request, context in
        MainActor.assumeIsolated { keys.sendKey(request, context: context) }
      })
    let sshActions = SSHActionHandlers(
      retryRemoteHelperAvailability: { [weak graph] _, context in
        MainActor.assumeIsolated {
          graph?.remoteHelperRetryTarget(context) == nil
            ? .unavailable(remoteHelperRetryUnavailable) : .available
        }
      },
      retryRemoteHelper: { [weak graph] request, context, _ in
        MainActor.assumeIsolated {
          guard let graph, let paneID = graph.remoteHelperRetryTarget(context),
            graph.terminalRuntimeRegistry.retrySSHRemoteCapability(for: paneID)
          else { return .unavailable(remoteHelperRetryUnavailable) }
          return .succeeded(.init(actionID: request.id))
        }
      },
      uploadFilesAvailability: { [weak graph] request, context in
        MainActor.assumeIsolated {
          graph?.prepareUploadPicker(request, context) == nil
            ? .unavailable(uploadFilesUnavailable) : .available
        }
      },
      uploadFiles: { [weak graph] request, context, _ in
        MainActor.assumeIsolated {
          guard let present = graph?.prepareUploadPicker(request, context)
          else { return .unavailable(uploadFilesUnavailable) }
          present()
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      },
      profileActions: graph.panels.profileActions(),
      connectProfileAsync: { [weak graph] profileID, revision, context in
        guard let graph else { return .unavailable(ForwardedWorkspaceGraph.offlineAction) }
        return await graph.sshProfileConnector()
          .connect(profileID: profileID, expectedRevision: revision, context: context)
      })
    let browserActions = makeBrowserActions(
      browser: graph.browser, workspaceStore: { store }, surfaceRegistry: graph.surfaceRegistry,
      focusPane: { [weak graph] paneID, tabID, _ in
        graph?.claimFocus(paneID, in: tabID) ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      },
      scheduleReconcile: { [weak graph] in graph?.browserCoordinator.scheduleRuntimeReconcile() },
      paneOpener: { [weak graph] in graph?.browserPaneOpener() })
    let closer = PaneCloser(
      sender: { [weak graph] in PaneCloser.sender(for: graph?.sessionWriter.sessionCommands) },
      isPresent: { [weak graph] target in
        graph.map { PaneCloser.isPresent(target, in: $0.workspaceStore) } ?? false
      },
      sshScope: { [weak graph] target in
        graph.flatMap { PaneCloser.sshScope(target, in: $0.workspaceStore) }
      })
    let creator = SessionCreator(
      sender: { [weak graph] in SessionCreator.sender(for: graph?.sessionWriter.sessionCommands) },
      store: { [weak graph] in graph?.workspaceStore })
    let tabActions = WorkspaceTabActionHandlers.storeBacked(
      storeProvider: selectedStore, storeProviderForContext: targetStore,
      focusPaneKeyboardOwner: { [weak graph] tabID, paneID, _ in
        // The tab strip follows the selection that just changed (a created tab is shown this way).
        defer { graph?.refreshProjection() }
        return graph?.claimFocus(paneID, in: tabID) ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      },
      closer: closer, creator: creator,
      titleOrderSender: { [weak graph] in TitleOrderCommand.sender(for: graph?.sessionWriter.sessionCommands) })
    let paneActions = PaneActionHandlers.storeBacked(
      storeProvider: selectedStore, storeProviderForContext: targetStore,
      terminalRuntimeBootstrap: bootstrap, terminalRuntimeRegistry: registry,
      claimPaneKeyboardFocus: { [weak graph] tabID, paneID, _, _ in
        graph?.claimFocus(paneID, in: tabID) ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      },
      closer: closer,
      creation: PaneCreation(
        sender: { [weak graph] in PaneCreation.sender(for: graph?.sessionWriter.sessionCommands) },
        focusGuard: { [weak graph] tabID in graph?.terminalLinkFocusGuard(in: tabID) ?? { false } }),
      arrangement: PaneArrangement(
        commands: { [weak graph] in graph?.sessionWriter.sessionCommands },
        focusGuard: { [weak graph] tabID in graph?.terminalLinkFocusGuard(in: tabID) ?? { false } }),
      titleOrderSender: { [weak graph] in TitleOrderCommand.sender(for: graph?.sessionWriter.sessionCommands) },
      surfaceForTab: graph.surfaceRegistry.surface(for:))
    let descriptors = BuiltInActions.descriptors(
      shellActions: .unavailable,
      workspaceActions: WorkspaceActionHandlers(
        create: { [weak graph] request, _, _ in
          MainActor.assumeIsolated {
            graph?.startCreateWorkspace(request, creator: creator)
              ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
          }
        },
        createAsync: { [weak graph] request, _, _, _ in
          await graph?.createWorkspace(request, creator: creator)
            ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
        },
        select: workspaceHandler, rename: workspaceRename.sync,
        renameAsync: workspaceRename.async,
        delete: { _, _, _ in
          .unavailable(
            ActionUnavailable(
              reason: "Delete needs the async dispatch.", diagnosticCode: "delete_requires_async"))
        },
        deleteAsync: { [weak graph] request, context, confirmation, _ in
          guard let graph else { return .unavailable(ForwardedWorkspaceGraph.offlineAction) }
          return await graph.deleteWorkspace(
            request, context: context, confirmation: confirmation, closer: closer)
        },
        next: workspaceHandler, previous: workspaceHandler),
      workspaceTabActions: tabActions, paneActions: paneActions,
      composerActions: graph.makeComposerActions(trace: trace), inputActions: inputActions,
      sshActions: sshActions,
      browserActions: browserActions,
      filePreviewActions: graph.files.previewActions(),
      fileTreeActions: graph.files.tree.actions(),
      gitActions: .make(
        store: { [weak graph] in graph?.git?.store },
        openDiffPane: { [weak graph] context, target in
          graph?.git?.openDiffPane(context, target: target)
            ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
        },
        openDiffPaneAsync: { [weak graph] context, target in
          await graph?.git?.openDiffPaneAsync(context, target: target)
            ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
        },
        openNativeDiff: { [weak graph] context, targetID, stash in
          await graph?.git?.openNativeDiff(context, targetID: targetID, stash: stash)
            ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
        }),
      gitBranchActions: .make { [weak graph] in graph?.git?.store },
      remoteSyncActions: .make { [weak graph] in graph?.git?.coordinator },
      gitHubActions: gitHubActions { [weak graph] id, context in
        guard let graph else { return nil }
        let current = graph.actionContext()
        guard current.workspace?.id == context.workspace?.id,
          current.workspaceTab?.id == context.workspaceTab?.id,
          current.repo?.root == context.repo?.root,
          current.repo?.contextGeneration == context.repo?.contextGeneration
        else { return nil }
        return graph.git?.github?.coordinator(for: id)
      },
      diffPaneActions: DiffPaneActionHandlers(
        availability: { [weak graph] paneID, kind in
          graph?.git?.diff.diffPaneActionAvailability(kind, for: paneID)
            ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
        },
        dispatch: { [weak graph] paneID, action in
          graph?.git?.diff.dispatchDiffPaneAction(action, for: paneID)
            ?? .unavailable(ForwardedWorkspaceGraph.gitUnavailable)
        }),
      snippetActions: graph.panels.snippetActions())
    let supported = descriptors.filter {
      switch $0.category {
      case .workspace: $0.id.rawValue.hasPrefix("workspace.")
      case .workspaceTab:
        !$0.id.rawValue.hasSuffix("_sidebar") || $0.id == "workspace_tab.toggle_git_sidebar"
          || ForwardedWorkspacePanels.sidebarMethods[$0.id] != nil
          || $0.id == ForwardedFilesRuntime.sidebarAction
      case .pane: $0.id.rawValue.hasPrefix("pane.")
      case .terminal: $0.id == "terminal.new_pane"
      case .filePreview: ForwardedFilesRuntime.previewActionIDs.contains($0.id)
      case .fileTree: ForwardedFilesRuntime.treeActionIDs.contains($0.id)
      case .git:
        $0.id.rawValue.hasPrefix("git.")
          || ($0.id.rawValue.hasPrefix("github.")
            && ForwardedGitHubRuntime.supportsReads(graph.handshake))
      case .snippets: ForwardedWorkspacePanels.snippetsActions.contains($0.id)
      case .ssh:
        $0.id == "ssh.connect_profile" || $0.id == "ssh.upload_files"
          || $0.id == "ssh.retry_remote_helper"
          || ForwardedWorkspacePanels.profilesActions.contains($0.id)
      case .browser, .composer: true
      case .system: $0.id == "input.send_key"
      default: false
      }
    }
    return try ActionRegistry(descriptors: (supported + graph.tools.descriptors()).map { descriptor in
      ActionDescriptor(
        id: descriptor.id, title: descriptor.title, category: descriptor.category,
        context: descriptor.context, payloadSchema: descriptor.payloadSchema,
        sideEffects: descriptor.sideEffects, requiresConfirmation: descriptor.requiresConfirmation,
        confirmationPrompt: descriptor.confirmationPrompt, recordsActivity: descriptor.recordsActivity,
        availability: { [weak graph] request, context in
          MainActor.assumeIsolated {
            guard let graph else { return .unavailable(ForwardedWorkspaceGraph.offlineAction) }
            if let refusal = graph.actionRefusal(request.id) { return .unavailable(refusal) }
            return descriptor.availability(request, context)
          }
        },
        asyncHandler: graph.panels.scopedHandler(descriptor.asyncHandler, for: descriptor.id),
        handler: descriptor.handler)
    })
  }
}
