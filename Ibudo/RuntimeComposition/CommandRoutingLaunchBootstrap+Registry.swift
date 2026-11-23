import Foundation
import IbudoCommands
import IbudoCore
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
        remoteToolDescriptors: RemoteToolActions.descriptors {
          [registry = terminal.registryAssembly.registry] action in
          try await registry.performRemoteToolAction(action)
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
        changesPaneActions: makeChangesPaneActions(),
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
      return .runtimeBacked {
        runtimeReference.runtime
      }
    }

    private func makeWorkspaceTabActions() -> WorkspaceTabActionHandlers {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let workspaceTabStoreForContext = dependencies.earlyHandlers.workspaceTabStore
      let terminalRuntimeBootstrap = terminal.bootstrap
      let terminalRuntimeRegistry = terminal.registryAssembly.registry
      let runtimeReference = foundation.runtimeReference
      return .storeBacked(
        storeProvider: { resolvedWorkspaceStore().selectedTabStore },
        storeProviderForContext: workspaceTabStoreForContext,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        focusPaneKeyboardOwner: { tabID, paneID, context in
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
        onTabClosed: { _, terminalPaneIDs in
          runtimeReference.runtime?.removeTerminalContextProviders(for: terminalPaneIDs)
          runtimeReference.runtime?.refreshSSHProfilePaneProjection()
          runtimeReference.runtime?.scheduleFilePreviewRuntimeReconcile()
          runtimeReference.runtime?.scheduleFileTreeRuntimeReconcile()
          runtimeReference.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
          runtimeReference.runtime?.scheduleBrowserRuntimeReconcile()
          runtimeReference.runtime?.scheduleDiffRuntimeReconcile()
        },
        reorderReporter: WorkspaceTabReorderReporter(
          traceRecorder: foundation.traceRecorder, activityStore: foundation.activityEventStore)
      )
    }

    private func makePaneActions() -> PaneActionHandlers {
      let resolvedWorkspaceStore = foundation.workspaceStore
      let workspaceTabStoreForContext = dependencies.earlyHandlers.workspaceTabStore
      let terminalRuntimeBootstrap = terminal.bootstrap
      let terminalRuntimeRegistry = terminal.registryAssembly.registry
      let runtimeTraceRecorder = foundation.traceRecorder
      let activityEventStore = foundation.activityEventStore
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
        activityEventStore: activityEventStore,
        lastPaneExitPolicy: lastPaneExitPolicy,
        onPaneClosed: { paneID in
          runtimeReference.runtime?.removeTerminalContextProviders(for: paneID)
          runtimeReference.runtime?.refreshSSHProfilePaneProjection()
          runtimeReference.runtime?.scheduleFilePreviewRuntimeReconcile()
          runtimeReference.runtime?.scheduleFileTreeRuntimeReconcile()
          runtimeReference.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
          runtimeReference.runtime?.releaseBrowserRuntime(for: paneID)
          runtimeReference.runtime?.releaseDiffRuntime(for: paneID)
          runtimeReference.runtime?.scheduleBrowserRuntimeReconcile()
          runtimeReference.runtime?.scheduleDiffRuntimeReconcile()
        },
        onTabClosed: { _, terminalPaneIDs in
          runtimeReference.runtime?.removeTerminalContextProviders(for: terminalPaneIDs)
          runtimeReference.runtime?.refreshSSHProfilePaneProjection()
          runtimeReference.runtime?.scheduleFilePreviewRuntimeReconcile()
          runtimeReference.runtime?.scheduleFileTreeRuntimeReconcile()
          runtimeReference.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
          runtimeReference.runtime?.scheduleBrowserRuntimeReconcile()
          runtimeReference.runtime?.scheduleDiffRuntimeReconcile()
        },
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
        isPaneKeyboardFocused: { tabID, paneID, context in
          runtimeReference.runtime?.paneHasKeyboardFocus(
            paneID,
            tabID: tabID,
            context: context
          ) == true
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
      let runtimeReference = foundation.runtimeReference
      return GitActionHandlers(
        openChanges: { _, target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.openChangesPaneFromFocusedGitContext(
            actionContext: context,
            selectedFile: target.path,
            diffMode: target.diffMode
          )
        },
        refresh: { _, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.refreshFocusedRepo(context: context)
        },
        stageAll: { _, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.stageAll(context: context)
        },
        unstageAll: { _, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.unstageAll(context: context)
        },
        stageFile: { _, path, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.stageFile(path: path, context: context)
        },
        unstageFile: { _, path, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.unstageFile(path: path, context: context)
        },
        stageFolder: { _, path, sectionID, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.stageFolder(
            path: path,
            sectionID: sectionID,
            context: context
          )
        },
        unstageFolder: { _, path, sectionID, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.unstageFolder(
            path: path,
            sectionID: sectionID,
            context: context
          )
        },
        commit: { _, message, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.commit(message: message, context: context)
        },
        amend: { _, message, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.commit(
            message: message, context: context, amend: true)
        },
        openCommitDiff: { _, targetID, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return await runtime.openNativeGitDiff(
            actionContext: context,
            targetID: targetID,
            stash: false
          )
        },
        openStashDiff: { _, targetID, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return await runtime.openNativeGitDiff(
            actionContext: context,
            targetID: targetID,
            stash: true
          )
        },
        createStashAvailability: { request, context in
          guard case .available = GitActionHandlers.createStashAvailability(request, context)
          else {
            return GitActionHandlers.createStashAvailability(request, context)
          }
          guard Thread.isMainThread else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeReference.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.stashMutationAvailability(
              targetID: nil,
              context: context
            )
          }
        },
        createStash: { _, target, message, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.createStash(
            target: target,
            message: message,
            context: context
          )
        },
        stashMutationAvailability: { request, context in
          guard case .available = GitActionHandlers.nativeTargetAvailability(request, context)
          else {
            return GitActionHandlers.nativeTargetAvailability(request, context)
          }
          guard Thread.isMainThread, case .string(let targetID) = request.payload["target_id"]
          else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeReference.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.stashMutationAvailability(
              targetID: targetID,
              context: context
            )
          }
        },
        stashAction: { action, _, targetID, context, confirmation in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.performStashAction(
            action,
            targetID: targetID,
            context: context,
            confirmation: confirmation
          )
        }
      )
    }

    private func makeGitBranchActions() -> GitBranchActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return GitBranchActionHandlers(
        availability: { request, context in
          guard Thread.isMainThread else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeReference.runtime else {
              return .unavailable(GitBranchActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.branchActionAvailability(
              request: request,
              context: context
            )
          }
        },
        mutationUnavailable: { request, context, unavailable in
          runtimeReference.runtime?.gitFocusedRepoRuntimeStore
            .recoverUnavailableBranchMutation(
              request: request,
              context: context,
              unavailable: unavailable
            )
        },
        openRenameCurrentBranchModal: { target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.openRenameCurrentBranchModal(
            target: target,
            context: context
          )
        },
        openCheckoutRemoteBranchModal: { target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return runtime.gitFocusedRepoRuntimeStore.openCheckoutRemoteBranchModal(
            target: target,
            context: context
          )
        },
        createBranch: { target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.createBranch(
            target: target,
            context: context
          )
        },
        renameCurrentBranch: { target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.renameCurrentBranch(
            target: target,
            context: context
          )
        },
        checkoutRemoteBranch: { target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.checkoutRemoteBranch(
            target: target,
            context: context
          )
        },
        switchBranch: { target, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.switchBranch(
            target: target,
            context: context
          )
        },
        deleteBranch: { target, context, confirmation in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return await runtime.gitFocusedRepoRuntimeStore.deleteBranch(
            target: target,
            context: context,
            confirmation: confirmation
          )
        }
      )
    }

    private func makeGitRemoteSyncActions() -> GitRemoteSyncActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return GitRemoteSyncActionHandlers(
        resolve: { request, context in
          guard Thread.isMainThread else {
            return .rejected(GitRemoteSyncActionHandlers.unavailableRuntime())
          }
          return MainActor.assumeIsolated {
            runtimeReference.runtime?.gitRuntimeCoordinator.resolveRemoteSyncAction(
              request, context: context)
              ?? .rejected(GitRemoteSyncActionHandlers.unavailableRuntime())
          }
        },
        dispatch: { action, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitRemoteSyncActionHandlers.unavailableRuntime())
          }
          return await runtime.gitRuntimeCoordinator.dispatchRemoteSyncAction(
            action, context: context)
        })
    }

    private func makeGitHubActions() -> GitHubActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return GitHubActionHandlers(
        availability: { request, context in
          guard Thread.isMainThread else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return MainActor.assumeIsolated {
            runtimeReference.runtime?.gitHubWorkflowCoordinator.availability(
              request, context: context)
              ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
        },
        refreshPullRequests: { targetID, _ in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.refresh(targetID: targetID)
        },
        selectPullRequestList: { targetID, filter, currentBranch, _ in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.selectPullRequestList(
            targetID: targetID, filter: filter, showsCurrentBranch: currentBranch)
        },
        openCreatePullRequestModal: { targetID, context in
          runtimeReference.runtime?.gitHubWorkflowCoordinator.openCreatePullRequest(
            targetID: targetID, context: context)
            ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
        },
        createPullRequest: { targetID, formID, _ in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.createPullRequest(
            targetID: targetID, formID: formID)
        },
        openPullRequest: { targetID, destination, _ in
          runtimeReference.runtime?.gitHubWorkflowCoordinator.openPullRequest(
            targetID: targetID, destination: destination)
            ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
        },
        copyPullRequestURL: { targetID, _ in
          runtimeReference.runtime?.gitHubWorkflowCoordinator.copyPullRequestURL(
            targetID: targetID)
            ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
        },
        checkoutPullRequest: { targetID, confirmation, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.checkoutPullRequest(
            targetID: targetID, confirmation: confirmation, context: context)
        },
        cancelCheckout: { targetID, _ in
          await runtimeReference.runtime?.gitHubWorkflowCoordinator.cancelCheckout(
            targetID: targetID)
            ?? .unavailable(GitHubActionHandlers.unavailableRuntime())
        },
        closePullRequest: { targetID, confirmation, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.closePullRequest(
            targetID: targetID, confirmation: confirmation, context: context)
        },
        openMergePullRequestModal: { targetID, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.openMergePullRequest(
            targetID: targetID, context: context)
        },
        mergePullRequest: { targetID, formID, confirmation, context in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(GitHubActionHandlers.unavailableRuntime())
          }
          return await runtime.gitHubWorkflowCoordinator.mergePullRequest(
            targetID: targetID, formID: formID, confirmation: confirmation,
            context: context)
        })
    }

    private func makeChangesPaneActions() -> ChangesPaneActionHandlers {
      let runtimeReference = foundation.runtimeReference
      return ChangesPaneActionHandlers(
        availability: { paneID, kind in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(ChangesPaneActionHandlers.missingRuntime())
          }
          return runtime.changesPaneActionAvailability(kind, paneID: paneID)
        },
        dispatch: { paneID, action in
          guard let runtime = runtimeReference.runtime else {
            return .unavailable(ChangesPaneActionHandlers.missingRuntime())
          }
          return runtime.dispatchChangesPaneAction(action, paneID: paneID)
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
  static let forwardedManagedSSHMethods = ServerSessionService.methods.union([
    "ssh.profiles.read", "ssh.connections.read", "ssh.connections.operation",
    "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit",
    "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
    "ssh.tools.read",
  ])

  static func forwardedPaneMethods(for actionID: ActionID) -> Set<String> {
    if actionID == "ssh.connect_profile" { return forwardedManagedSSHMethods }
    if actionID.rawValue.hasPrefix("browser.") { return forwardedBrowserMethods }
    return []
  }

  static func makeForwardedRegistry(for graph: ForwardedWorkspaceGraph) throws -> ActionRegistry {
    let workspaceHandler: ActionHandler = { [weak graph] request, context, confirmation in
      MainActor.assumeIsolated {
        graph?.performWorkspaceAction(request, context: context, confirmation: confirmation)
          ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      }
    }
    let store = graph.workspaceStore
    let selectedStore: @MainActor () -> WorkspaceTabStore = { store.selectedTabStore }
    let targetStore: WorkspaceTabStoreForActionContextProvider = { context in
      context.workspaceTab.flatMap { store.workspace(containingTabID: $0.id)?.tabStore }
    }
    let bootstrap = graph.terminalBootstrap
    let registry = graph.terminalRuntimeRegistry
    let ssh = ServerSSHService(client: graph.serviceClient)
    let sshActions = SSHActionHandlers(
      resolveProfileIdentity: { profileID in
        guard case .valid(let profile) = try await ssh.profile(id: profileID) else { return nil }
        return try SSHPaneLaunchIdentity(profile: profile)
      },
      profileActions: graph.panels.profileActions(),
      createPaneIdentity: { [weak graph] identity, context in
        graph?.createManagedSSHPane(identity, context: context)
          ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      })
    let browserActions = makeBrowserActions(
      browser: graph.browser, workspaceStore: { store }, surfaceRegistry: graph.surfaceRegistry,
      focusPane: { [weak graph] paneID, tabID, _ in
        graph?.claimFocus(paneID, in: tabID) ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      },
      scheduleReconcile: { [weak graph] in graph?.browserCoordinator.scheduleRuntimeReconcile() },
      schedulePersistence: { [weak graph] in
        graph?.sessionPersistenceCoordinator.scheduleDebouncedWrite(reason: $0)
      })
    let tabActions = WorkspaceTabActionHandlers.storeBacked(
      storeProvider: selectedStore, storeProviderForContext: targetStore,
      terminalRuntimeBootstrap: bootstrap, terminalRuntimeRegistry: registry,
      focusPaneKeyboardOwner: { [weak graph] tabID, paneID, _ in
        graph?.claimFocus(paneID, in: tabID) ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      })
    let paneActions = PaneActionHandlers.storeBacked(
      storeProvider: selectedStore, storeProviderForContext: targetStore,
      terminalRuntimeBootstrap: bootstrap, terminalRuntimeRegistry: registry,
      claimPaneKeyboardFocus: { [weak graph] tabID, paneID, _, _ in
        graph?.claimFocus(paneID, in: tabID) ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
      },
      isPaneKeyboardFocused: { [weak graph] tabID, paneID, _ in
        graph?.paneHasKeyboardFocus(paneID, in: tabID) == true
      },
      surfaceForTab: graph.surfaceRegistry.surface(for:))
    let descriptors = BuiltInActions.descriptors(
      shellActions: .unavailable,
      workspaceActions: WorkspaceActionHandlers(
        create: workspaceHandler, select: workspaceHandler, rename: workspaceHandler,
        delete: workspaceHandler,
        deleteAsync: { [weak graph] request, context, confirmation, _ in
          await graph?.performWorkspaceDeletionAcknowledged(
            request, context: context, confirmation: confirmation)
            ?? .unavailable(ForwardedWorkspaceGraph.offlineAction)
        },
        next: workspaceHandler, previous: workspaceHandler),
      workspaceTabActions: tabActions, paneActions: paneActions, sshActions: sshActions,
      browserActions: browserActions,
      filePreviewActions: graph.files.previewActions(),
      fileTreeActions: graph.files.tree.actions(),
      snippetActions: graph.panels.snippetActions())
    let supported = descriptors.filter {
      switch $0.category {
      case .workspace: $0.id.rawValue.hasPrefix("workspace.")
      case .workspaceTab:
        !$0.id.rawValue.hasSuffix("_sidebar") || ForwardedWorkspacePanels.sidebarActions.contains($0.id)
          || $0.id == ForwardedFilesRuntime.sidebarAction
      case .pane: $0.id.rawValue.hasPrefix("pane.")
      case .terminal: $0.id == "terminal.new_pane"
      case .filePreview: ForwardedFilesRuntime.previewActionIDs.contains($0.id)
      case .fileTree: ForwardedFilesRuntime.treeActionIDs.contains($0.id)
      case .snippets: ForwardedWorkspacePanels.snippetsActions.contains($0.id)
      case .ssh: $0.id == "ssh.connect_profile" || ForwardedWorkspacePanels.profilesActions.contains($0.id)
      case .browser: true
      default: false
      }
    }
    return try ActionRegistry(descriptors: supported.map { descriptor in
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
