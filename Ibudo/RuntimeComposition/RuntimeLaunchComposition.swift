import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
enum RuntimeLaunchComposition {
  static func runtime(inputs: RuntimeLaunchInputs) throws -> IbudoRuntime {
    let prelude = RuntimeLaunchFoundationComposition.makePrelude(inputs: inputs)
    let runtimeSpan = prelude.traceRecorder.startSpan(name: "startup.runtime", category: .startup)

    do {
      let foundation = RuntimeLaunchFoundationComposition.makeFoundation(
        inputs: inputs, prelude: prelude)
      let terminal = TerminalRuntimeBootstrap.makeCompositionAssembly(
        inputs: inputs, foundation: foundation)
      let filesPreviewTree = FilesRuntimeComposition.makePreviewTreeAssembly(
        inputs: inputs.files,
        foundation: foundation
      )
      RemoteFilesRuntimeComposition.configure(
        filesPreviewTree, registry: terminal.registryAssembly.registry, foundation: foundation)
      let git = GitRuntimeComposition.makeAssembly(
        core: inputs.core, inputs: inputs.git, presentation: inputs.presentation,
        foundation: foundation,
        terminalRegistry: terminal.registryAssembly.registry)
      let filesRuntime = FilesRuntimeComposition.makeSearchWatchAssembly(
        inputs: FilesRuntimeComposition.SearchWatchInputs(
          services: inputs.files.services,
          database: inputs.core.clientDatabase,
          runtimeSearcher: inputs.files.searchRuntimeSearcher,
          localWatchStarter: inputs.files.localWatchStarter,
          previewTree: filesPreviewTree,
          runtimeTraceRecorder: foundation.traceRecorder,
          activityEventStore: foundation.activityEventStore
        ))
      let browser = BrowserRuntimeComposition.makeAssembly(
        inputs: inputs.browser, foundation: foundation)
      let diff = DiffRuntimeComposition.makeAssembly(
        inputs: inputs.diff, foundation: foundation)
      let actions = try CommandRoutingLaunchBootstrap.makeActions(
        inputs: inputs, foundation: foundation, terminal: terminal,
        filesRuntime: filesRuntime, browser: browser)
      let coordinator = RuntimePersistenceComposition.makeCoordinator(
        inputs: inputs, foundation: foundation, terminal: terminal,
        registry: actions.registryAssembly)
      defer {
        AppShellRestorer.finishApplyingRestore(
          ifNeeded: foundation.startupRestoreApplication,
          coordinator: coordinator
        )
      }
      let persistence = try RuntimePersistenceComposition.makeWorkspaceRouting(
        RuntimeLaunchPersistenceDependencies(
          inputs: inputs, foundation: foundation, terminal: terminal,
          actions: actions, coordinator: coordinator))
      let commandRouting = try CommandRoutingLaunchBootstrap.makeRuntime(
        inputs: inputs, foundation: foundation, actions: actions,
        persistence: persistence, runtimeSpan: runtimeSpan)
      let localControlEndpoint = RuntimePersistenceComposition.startLocalControl(
        inputs: inputs, foundation: foundation, terminal: terminal,
        persistence: persistence, commandRoutingRuntime: commandRouting.runtime)
      AppShellRestorer.applyRuntimeRestoration(
        inputs: inputs, foundation: foundation, persistence: persistence,
        terminal: terminal, browser: browser)
      let focus = RuntimeFocusComposition.makeFocus(
        RuntimeLaunchFocusDependencies(
          foundation: foundation, terminal: terminal, browser: browser,
          earlyHandlers: actions.earlyHandlers, persistence: persistence))
      let controller = CommandRoutingLaunchBootstrap.makeController(
        RuntimeLaunchCommandPaletteDependencies(
          inputs: inputs, foundation: foundation, filesRuntime: filesRuntime,
          registry: actions.registryAssembly,
          commandRoutingRuntime: commandRouting.runtime,
          postDispatchObserver: persistence.postDispatchObserver, focus: focus),
        localControlReads: (localControlEndpoint as? LocalControlEndpointRuntime)?.reads)

      let runtime = try makeRuntime(
        RuntimeLaunchFinalDependencies(
          inputs: inputs, foundation: foundation, terminal: terminal,
          filesRuntime: filesRuntime, git: git, browser: browser, diff: diff,
          persistence: persistence,
          commandRouting: commandRouting, localControlEndpoint: localControlEndpoint,
          focus: focus, controller: controller, coordinator: coordinator))
      if let endpoint = localControlEndpoint as? LocalControlEndpointRuntime {
        endpoint.reads.gitStore = runtime.gitFocusedRepoRuntimeStore
      }
      let remotePreviewInputs = RuntimeLaunchFileActionInputs(
        inputs: inputs, foundation: foundation,
        filesRuntime: filesRuntime, earlyHandlers: actions.earlyHandlers)
      let openRemotePreview = CommandRoutingLaunchBootstrap.makeRemoteFilePreviewCreationHandler(
        remotePreviewInputs)
      if let service = inputs.persistence.serverSessionPersistence?.service,
        ForwardedToolsRuntime.ordinaryMethods.isSubset(of: service.client.pinnedLocalOwnerMethods)
      {
        let tools = ForwardedToolsRuntime(local: runtime, service: service)
        tools.onChange = { [weak runtime] in
          runtime?.commandPaletteController.refreshResultsIfOpen()
        }
        runtime.ordinaryTerminalTools = tools
      }
      runtime.localControlSocketPath = localControlEndpoint?.socketPath
      runtime.openToolSSHPreview = openRemotePreview
      runtime.openToolSSHPreviewAsync = CommandRoutingLaunchBootstrap.makeRemoteFilePreviewAsyncHandler(
        remotePreviewInputs)
      runtime.bindTerminalLinkOpening()
      let openGitFilePreview:
        (GitRepositoryID, PaneContentID, String, ActionContextSnapshot) -> String? = {
          [weak runtime] repository, sourcePaneID, path, context in
          guard let runtime else {
            GestureFailurePresenter.report("stale_context")
            return "The repository context is unavailable."
          }
          let request = ActionRequest(
            id: "file_preview.open",
            payload: [
              "path": .string(path), "root_path": .string(repository.root),
            ])
          let result: ActionDispatchResult
          switch repository.endpoint {
          case .local:
            result = actions.fileActions.previewActions.open(request, context)
          case .ssh(let identity):
            guard
              let location = try? RemoteFileLocation(
                sourcePaneContentID: sourcePaneID,
                launchIdentity: identity, rootPath: repository.root, path: path)
            else {
              GestureFailurePresenter.report("invalid_location")
              return "The remote file path is invalid."
            }
            switch openRemotePreview(location, nil, context) {
            case .succeeded: result = .succeeded(ActionDispatchReceipt(actionID: request.id))
            case .unavailable(let error): result = .unavailable(error)
            case .failed(let error): result = .failed(error)
            }
          }
          GestureFailurePresenter.report(result)
          observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
          switch result {
          case .succeeded: return nil
          case .requiresConfirmation:
            return "Open this file from the Files panel to confirm the action."
          case .unavailable(let error): return error.reason
          case .failed(let error): return error.message
          }
        }
      runtime.gitFocusedRepoRuntimeStore.openSidebarFilePreview = { [weak runtime] captured, path in
        guard let runtime, let context = runtime.actionContext(tabID: captured.workspaceTabID),
          let model = runtime.gitFocusedRepoRuntimeStore.model(for: captured.workspaceTabID),
          runtime.gitFocusedRepoRuntimeStore.actionContext(context, matches: model)
        else {
          GestureFailurePresenter.report("stale_context")
          return "The repository context changed. Retry from the current file list."
        }
        return openGitFilePreview(
          captured.repositoryID, captured.sourcePaneContentID, path, context)
      }
      runtime.diffRuntimeCoordinator.nativeConflictStore = runtime.gitFocusedRepoRuntimeStore
      runtime.diffRuntimeCoordinator.sshProfileDisplayName = { id in
        inputs.ssh.profileSnapshot().first { $0.id == id }?.displayName
      }
      runtime.diffRuntimeCoordinator.openNativeFilePreview = {
        [weak runtime] paneID, captured, sourcePaneID, path in
        guard let runtime,
          let owner = runtime.workspaceStore.workspace(containingPaneContentID: paneID),
          let tabID = owner.workspaceTabID, let context = runtime.actionContext(tabID: tabID)
        else {
          GestureFailurePresenter.report("pane_not_found")
          return "The Diff pane is no longer available."
        }
        return openGitFilePreview(captured.repositoryID, sourcePaneID, path, context)
      }
      let localBinding = inputs.core.localBinding
      if let localBinding {
        runtime.configureSharedComposerComments(localBinding)
      }
      runtime.gitFocusedRepoRuntimeStore.sidebarCommentOwner = { [weak runtime] context in
        guard let runtime,
          let owner = runtime.workspaceStore.workspace(
            containingPaneContentID: context.sourcePaneContentID),
          owner.workspaceTabID == context.workspaceTabID, owner.workspaceID == context.workspaceID
        else { return nil }
        let shared = localBinding?.sharedComposerComments()
        guard localBinding == nil || shared != nil else { return nil }
        return DiffPaneCommentOwner(
          store: owner.tabStore, tabID: context.workspaceTabID, shared: shared,
          didMutate: { [weak runtime] in runtime?.workspaceProjectionInvalidationObserver?() })
      }
      runtimeSpan.finish(status: .succeeded)
      return runtime
    } catch let cancellation as CancellationError {
      runtimeSpan.cancel()
      throw cancellation
    } catch {
      runtimeSpan.fail(error: error)
      throw error
    }
  }

  private static func makeRuntime(_ dependencies: RuntimeLaunchFinalDependencies) throws
    -> IbudoRuntime
  {
    let inputs = dependencies.inputs
    let foundation = dependencies.foundation
    let terminal = dependencies.terminal
    let filesRuntime = dependencies.filesRuntime
    let git = dependencies.git
    let browser = dependencies.browser
    let diff = dependencies.diff
    let persistence = dependencies.persistence
    let commandRouting = dependencies.commandRouting
    let focus = dependencies.focus
    let controller = dependencies.controller
    let coordinator = dependencies.coordinator
    let gitHubWorkflowExecutorReference = GitHubWorkflowExecutorReference()
    let runtime = IbudoRuntime(
      localServer: inputs.core.localServer,
      remoteDisplayed: foundation.runtimeReference.remoteDisplayed,
      configuration: inputs.core.configuration,
      database: inputs.core.database,
      activityEventStore: foundation.activityEventStore,
      runtimeTraceRecorder: foundation.traceRecorder,
      commandRoutingRuntime: commandRouting.runtime,
      workspaceTabLifecycleRecorder: foundation.workspaceTabLifecycleRecorder,
      workspaceStore: persistence.activeWorkspaceStore,
      workspaceRuntimeAccess: persistence.workspaceRuntimeAccess,
      terminalRuntimeRegistry: terminal.registryAssembly.registry,
      terminalRuntimeBootstrap: terminal.bootstrap,
      terminalMetadataCoordinator: persistence.terminalMetadataCoordinator,
      bonsplitWorkspaceTabSurfaceRegistry: foundation.surfaceRegistry,
      filePreviewRuntimeStore: filesRuntime.previewTree.previewStore,
      fileTreeRuntimeStore: filesRuntime.previewTree.treeStore,
      fileSearchRuntimeStore: filesRuntime.searchStore,
      gitFocusedRepoRuntimeStore: git.workspace.runtimeStore,
      gitHubRepositoryStore: git.github.repositoryStore,
      gitHubOperationCoordinator: git.github.operationCoordinator,
      gitHubRunCleanup: git.github.runCleanup,
      gitOperationQueue: git.workspace.operationQueue,
      gitRemoteSyncWorkflowCoordinator: git.workspace.remoteSyncWorkflowCoordinator,
      gitRemoteSyncAuthority: git.workspace.remoteSyncAuthority,
      gitHubHTTPExecutor: git.githubHTTPExecutor,
      gitHubBackendProvider: git.githubBackendProvider,
      gitHubOwnerMutation: git.githubOwnerMutation,
      gitCommandRunner: git.gitCommandRunner,
      gitHubRestoration: git.github.restoration,
      gitHubWorkflowExecutorReference: gitHubWorkflowExecutorReference,
      gitHubWorkflowLifecycleTestSeam: inputs.git.githubWorkflowLifecycleTestSeam,
      gitHubReconcileUnresolved: git.github.reconcileUnresolved,
      gitRefreshCoordinator: git.workspace.refreshCoordinator,
      fileWatchRefreshCoordinator: filesRuntime.watchCoordinator,
      browserRuntimeStore: browser.runtimeStore,
      browserExternalURLOpener: browser.externalURLOpener,
      browserPasteboardCopyResult: browser.pasteboardCopyResult,
      browserSearchEngine: browser.searchEngine,
      diffRendererRuntimeStore: diff.runtimeStore,
      diffDocumentProviderFactory: diff.documentProviderFactory,
      diffPaneRuntimeDependencies: git.workspace.diffPaneRuntimeDependencies,
      snippetStore: foundation.snippetStore,
      serverSnippets: foundation.serverSnippets,
      snippetLoader: foundation.snippetLoader,
      snippets: foundation.initialSnippets,
      snippetsLoadState: foundation.initialSnippetLoadState,
      actionDispatcher: commandRouting.dispatcher,
      localControlRuntimeIdentity: terminal.localControlRuntimeIdentity,
      localControlEndpoint: dependencies.localControlEndpoint,
      localPortDiscoveryStore: foundation.localPortDiscoveryStore,
      commandUsageStore: foundation.usageStore,
      usageScoreCache: foundation.usageScoreCache,
      commandPaletteController: controller,
      focusTransitionCoordinator: focus.coordinator,
      sessionPersistenceCoordinator: coordinator,
      nvimRPCClient: inputs.tools.nvimRPCClient,
      postDispatchObserver: persistence.postDispatchObserver,
      workspaceTabMutationObserver: persistence.workspaceTabMutationObserver,
      workspaceProjectionInvalidationObserver:
        inputs.presentation.workspaceProjectionInvalidationObserver,
      terminalContextProviderStore: TerminalContextProviderStore(),
      paneKeyboardFocusState: persistence.paneKeyboardFocusState,
      pendingBrowserWebViewFocusRequests: browser.pendingWebViewFocusRequests,
      browserAddressFocusRegistry: browser.addressFocusRegistry,
      tmuxIdentityRegistry: terminal.tmuxIdentityRegistry,
      tmuxContextProvider: terminal.tmuxContextProvider,
      tmuxNow: inputs.tools.tmuxNow,
      tmuxProviderRefreshWait: inputs.tools.tmuxProviderRefreshWait,
      refreshSSHProfileSnapshot: inputs.ssh.refreshProfiles,
      refreshSSHProfilePaneSnapshot: {
        let profiles = inputs.ssh.profileSnapshot()
        SSHProfilePaneNames.refresh(
          in: persistence.activeWorkspaceStore,
          readProfile: { id in profiles.first { $0.id == id }.map(SSHProfileReadResult.valid) }
        ) { tabID, pane in
          foundation.surfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
          if let context = pane.filePreviewContext {
            filesRuntime.previewTree.previewStore.model(for: pane.id)?.updateContextWithoutReload(
              context)
          }
        }
        inputs.ssh.publishPaneProjection(in: persistence.activeWorkspaceStore)
      }
    )
    let productionExecutor = runtime.gitHubProductionWorkflowCoordinator
    let executor =
      inputs.git.githubWorkflowExecutorFactory?(runtime, productionExecutor) ?? productionExecutor
    try gitHubWorkflowExecutorReference.bind(executor)
    try gitHubWorkflowExecutorReference.requireBound()
    runtime.settingsConfiguration = terminal.configurationOwner
    foundation.runtimeReference.runtime = runtime
    scheduleInitialRuntimeWork(runtime, persistence: persistence, coordinator: coordinator)
    return runtime
  }

  private static func scheduleInitialRuntimeWork(
    _ runtime: IbudoRuntime,
    persistence: RuntimeLaunchPersistenceAssembly,
    coordinator: SessionPersistenceCoordinator
  ) {
    runtime.scheduleInitialSnippetsLoad()
    runtime.refreshSSHProfiles()
    runtime.refreshSSHProfilePaneProjection()
    runtime.scheduleFilePreviewRuntimeReconcile()
    if persistence.workspaceLaunchState.didApplyRestoredState {
      runtime.restoreSelectedSessionFocus()
      runtime.scheduleFileTreeRuntimeReconcile()
    }
    runtime.scheduleGitFocusedRepoRuntimeReconcile()
    runtime.scheduleDiffRuntimeReconcile()
    coordinator.seedServerBaselineIfPreservingStartupRows()
    AppShellRestorer.finishStartupPreservation(
      ifRestored: persistence.workspaceLaunchState,
      coordinator: coordinator
    )
  }
}

@MainActor
private struct RuntimeLaunchFinalDependencies {
  let inputs: RuntimeLaunchInputs
  let foundation: RuntimeLaunchFoundationAssembly
  let terminal: TerminalRuntimeCompositionAssembly
  let filesRuntime: FilesRuntimeAssembly
  let git: GitRuntimeAssembly
  let browser: BrowserRuntimeAssembly
  let diff: DiffRuntimeAssembly
  let persistence: RuntimeLaunchPersistenceAssembly
  let commandRouting: CommandRoutingLaunchRuntimeAssembly
  let localControlEndpoint: LocalControlEndpointLifecycle?
  let focus: RuntimeLaunchFocusAssembly
  let controller: CommandPaletteController
  let coordinator: SessionPersistenceCoordinator
}
