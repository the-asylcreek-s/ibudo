import AppKit
import Bonsplit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
@_spi(WorkspaceLifecycle) @_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import Observation
import os
import SwiftUI

@MainActor
@Observable
private final class SnippetsPresentationState {
  var snippets: [Snippet]
  var loadState: SnippetsPanelLoadState

  init(snippets: [Snippet], loadState: SnippetsPanelLoadState) {
    self.snippets = snippets
    self.loadState = loadState
  }
}

@MainActor
final class IbudoRuntime {
  let imagePasteWindows = NSHashTable<NSWindow>.weakObjects()
  var imagePasteOwner: SSHImagePasteOwner?
  var uploadActivityOwner: UploadActivityOwner?
  lazy var filePreviewDownloads = makeFilePreviewDownloads()
  var uploadPickerCoordinator: UploadPickerCoordinator?
  var imagePasteActivityPanels: [String: ActivityDiagnosticsPanelController] = [:]
  lazy var activityDiagnostics = makeActivityDiagnosticsOwner()
  var readStorageDiagnostics: (@Sendable () async throws -> DatabaseDiagnosticsReport)?
  var diagnosticsWriter: RuntimeTraceFileWriter?
  var settingsConfiguration: AppConfigurationOwner?
  var settingsWindowController: SettingsWindowController?
  var usageReportSource: UsageReportSource?
  var remoteServers: RemoteServersRuntime {
    didSet {
      guard oldValue !== remoteServers else { return }
      remoteServers.displayedFlag = oldValue.displayedFlag
      oldValue.displayedFlag = nil
      remoteServers.onLocalWorkspaceDisplayChanged = oldValue.onLocalWorkspaceDisplayChanged
      oldValue.onLocalWorkspaceDisplayChanged = nil
      remoteServers.prepareUploadPicker = oldValue.prepareUploadPicker
    }
  }
  var ordinaryTerminalTools: ForwardedToolsRuntime?
  /// Bumped when a managed SSH pane's remote tools change; views that offer them read it.
  let remoteToolRevision = ObservedRevision()
  var localControlSocketPath: String?
  var localToolOpenService: ServerToolOpenService?
  var openToolLocalPreview: FilePreviewActionHandlers?
  var openToolSSHPreview: (@MainActor (RemoteFileLocation, Int?, ActionContextSnapshot) -> FilePreviewActionResult)?
  let localGraphID = UUID()
  var composerCommentObserver: ComposerCommentObserver?

  var activeGraphID: UUID { remoteServers.activeGraph?.id ?? localGraphID }
  var workspaceServices: RemoteServersRuntime.WorkspaceServices { remoteServers.workspaceServices }

  var workspaceGitStore: GitFocusedRepoRuntimeStore? {
    switch workspaceServices {
    case .local: gitFocusedRepoRuntimeStore
    case .forwarded(let graph): graph.git?.store
    case .unavailable: nil
    }
  }

  var workspaceGitPresentationIsCurrent: @MainActor @Sendable () -> Bool {
    let identity = workspaceServicesIdentity
    let revision = remoteServers.workspaceSelectionRevision
    return { @MainActor [weak self] in
      self?.workspaceServicesIdentity == identity
        && self?.remoteServers.workspaceSelectionRevision == revision
    }
  }

  var workspaceServicesIdentity: AnyHashable {
    switch workspaceServices {
    case .local: AnyHashable(localGraphID)
    case .forwarded(let graph): AnyHashable(graph.id)
    case .unavailable(let serverID): AnyHashable(serverID)
    }
  }

  func activeActionContext(focusedWindowID: String?) -> ActionContextSnapshot {
    if let graph = remoteServers.activeGraph {
      return graph.actionContext(focusedWindowID: focusedWindowID)
    }
    guard workspaceServices.isLocal else {
      return ActionContextSnapshot(focusedWindowID: focusedWindowID)
    }
    return currentActionContext(focusedWindowID: focusedWindowID)
  }

  func focusActiveWorkspace(in window: NSWindow?) {
    let graph = remoteServers.activeGraph
    AppShellRouteContextProvider.focusTransitionCoordinator =
      graph == nil ? focusTransitionCoordinator : nil
    if let graph {
      focusTransitionCoordinator.invalidatePendingFocus()
      if let window {
        graph.terminalRuntimeRegistry.bindMainWindow(window)
        graph.browserCoordinator.bindMainWindow(window)
      }
      graph.focusSelectedPane()
      logSettledFocus(in: window, graph: graph)
    } else {
      focusSelectedLocalWorkspacePane()
    }
  }

  // Shows what holds the keyboard once a remote workspace's attach work has settled.
  private func logSettledFocus(in window: NSWindow?, graph: ForwardedWorkspaceGraph) {
    let tab = graph.workspaceStore.selectedTabStore.selectedTab
    let paneID = tab?.focusState.selectedPaneContentID
    let kind = tab?.paneContents.first { $0.id == paneID }?.kind
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak window, weak graph] in
      // A later switch makes this sample describe a pane the user already left.
      guard let self, let graph, remoteServers.activeGraph === graph,
        graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID == paneID
      else { return }
      let responder = window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
      Self.focusLogger.notice(
        "remote.settled pane=\(paneID?.rawValue.prefix(8) ?? "nil", privacy: .public) kind=\(kind.map { String(describing: $0) } ?? "nil", privacy: .public) responder=\(responder, privacy: .public) key=\(window?.isKeyWindow == true)")
    }
  }

  private static let focusLogger = Logger(subsystem: "com.ibudo.app", category: "TerminalFocus")

  private func focusSelectedLocalWorkspacePane() {
    guard workspaceServices.isLocal,
      let tab = selectedWorkspaceTabStore.selectedTab,
      let pane = tab.focusState.selectedPaneContentID
    else { return }
    _ = focusPaneKeyboardOwner(
      pane, tabID: tab.id, context: currentActionContext(focusedWindowID: "main-window"),
      reason: .paneFocusAction)
  }

  let localServer: LocalServerService
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let activityEventStore: any ActivityEventSink
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let commandRoutingRuntime: CommandRoutingRuntime
  let workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording
  let workspaceStore: WorkspaceStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  let terminalRuntimeBootstrap: TerminalRuntimeBootstrap
  let terminalMetadataCoordinator: TerminalMetadataCoordinator
  let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let filePreviewRuntimeStore: FilePreviewRuntimeStore
  let fileTreeRuntimeStore: FileTreeRuntimeStore
  let fileSearchRuntimeStore: FileSearchRuntimeStore
  let gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore
  private var currentPullRequestRefresh: (targetID: String, task: Task<Void, Never>)?
  let gitHubRepositoryStore: GitHubRepositoryStore
  let gitHubOperationCoordinator: GitHubOperationCoordinator
  let gitHubRunCleanup: GitHubPullRequestMutationService.RunCleanup
  let gitOperationQueue: GitOperationQueue
  lazy var gitAuthorAvatarService = GitAuthorAvatarService(
    executor: gitHubHTTPExecutor, gitRunner: gitCommandRunner)
  let gitHubHTTPExecutor: any GitHubHTTPExecuting
  let gitHubBackendProvider: GitHubBackendProvider
  let gitHubOwnerMutation: GitHubOwnerMutationWorkflow?
  let gitCommandRunner: any GitCommandRunning
  let gitHubRestoration: Task<Void, Error>
  let gitHubWorkflowExecutorReference: GitHubWorkflowExecutorReference
  private let gitHubWorkflowLifecycleTestSeam: GitHubProductionWorkflowCoordinator.LifecycleTestSeam
  private let gitHubReconcileUnresolved: GitHubWorkflowCoordinator.ReconcileUnresolved
  lazy var gitHubWorkflowCoordinator = GitHubWorkflowCoordinator(
    repositoryStore: gitHubRepositoryStore,
    focusedRepoStore: gitFocusedRepoRuntimeStore,
    operationCoordinator: gitHubOperationCoordinator,
    restoration: gitHubRestoration,
    activityEventStore: activityEventStore,
    traceRecorder: runtimeTraceRecorder,
    backendProvider: gitHubBackendProvider,
    resolveRepository: { [gitHubHTTPExecutor, gitCommandRunner] root in
      try await GitHubService(executor: gitHubHTTPExecutor, gitRunner: gitCommandRunner)
        .resolveRepository(at: root)
    },
    resolvePublishedHead: { [gitHubHTTPExecutor, gitCommandRunner] localRepositoryID, upstream in
      try await GitHubPublishedHeadResolver(
        gitRunner: gitCommandRunner,
        gitHubService: GitHubService(executor: gitHubHTTPExecutor)
      ).resolve(localRepositoryID: localRepositoryID, upstream: upstream)
    },
    observeCreateHead: { [gitHubHTTPExecutor] selection in
      try await GitHubService(executor: gitHubHTTPExecutor).createHeadObservation(
        repository: selection.remote.repositoryID, fullRef: selection.headFullRef)
    },
    resolveMergeAuthority: { [gitHubHTTPExecutor] repository, number in
      try await GitHubService(executor: gitHubHTTPExecutor).mergeAuthority(
        repository: repository, number: number)
    },
    reconcileUnresolved: gitHubReconcileUnresolved,
    ownerMutation: gitHubOwnerMutation,
    executorReference: gitHubWorkflowExecutorReference,
    browserHandoff: { [unowned self] in
      GitHubBrowserHandoff(
        destination: self.configuration?.config.browser.pullRequestOpenDestination
          ?? .systemBrowser,
        externalOpen: self.browserExternalURLOpener.open,
        embeddedOpen: { [unowned self] url, workspaceTabID in
          self.actionDispatcher.dispatch(
            ActionRequest(
              id: "browser.open_url",
              payload: [
                "url": .string(url.absoluteString),
                "workspace_tab_id": .string(workspaceTabID.rawValue),
              ]),
            context: self.currentActionContextSnapshot())
            == .succeeded(ActionDispatchReceipt(actionID: "browser.open_url"))
        })
    },
    copyToPasteboard: { [unowned self] in self.browserPasteboardCopyResult($0) })
  lazy var gitHubProductionWorkflowCoordinator = GitHubProductionWorkflowCoordinator(
    executor: gitHubHTTPExecutor, gitRunner: gitCommandRunner,
    operationQueue: gitOperationQueue,
    operationCoordinator: gitHubOperationCoordinator,
    runCleanup: gitHubRunCleanup,
    focusedRepoStore: gitFocusedRepoRuntimeStore,
    lifecycleTestSeam: gitHubWorkflowLifecycleTestSeam,
    ownerMutation: gitHubOwnerMutation,
    backendProvider: gitHubBackendProvider,
    runtimeProvider: { [weak self] in self })
  let fileWatchRefreshCoordinator: FileWatchRefreshCoordinator
  let browserRuntimeStore: BrowserRuntimeStore
  lazy var portsPanelController = PortsPanelController(
    scan: { [weak self] reason in
      guard let self else { return LocalPortSnapshot(status: .unavailable) }
      return await self.refreshLocalPorts(reason: reason).snapshot
    },
    copyURL: { [weak self] in self?.browserPasteboardCopyResult($0) ?? false },
    openURL: { [weak self] url in
      self?.browserExternalURLOpener.open(
        BrowserExternalOpenRequest(
          url: url, source: .action("ports.open_in_system_browser"), disposition: .systemBrowser)
      ) == .accepted
    },
    recordAction: { [weak self] action, outcome in
      self?.runtimeTraceRecorder.startSpan(
        name: "ports.panel.action", category: .action,
        attributes: [
          "ports.action": .string(action.rawValue),
          "ports.outcome": .string(outcome.rawValue),
        ]
      ).finish(status: outcome == .succeeded ? .succeeded : .failed)
    })

  let browserExternalURLOpener: BrowserExternalURLOpener
  let browserPasteboardCopyResult: @Sendable (String) -> Bool
  let diffRendererRuntimeStore: DiffRendererRuntimeStore
  let snippetStore: SnippetStore?
  let serverSnippets: ServerSnippetsRuntime?
  let snippetLoader: SnippetRuntimeLoader
  let actionDispatcher: ActionDispatcher
  let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  let localPortDiscoveryStore: LocalPortDiscoveryStore
  let commandUsageStore: CommandUsageStore
  private let usageScoreCache: CommandUsageScoreCache
  let commandPaletteController: CommandPaletteController
  /// Set by `workspace.open_rename_modal`; the status-bar switcher opens its rename sheet.
  let workspaceRenameIntent = WorkspaceRenameIntentState()
  let focusTransitionCoordinator: FocusTransitionCoordinator
  let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  let nvimRPCClient: any NvimRPCClient
  let postDispatchObserver: ActionPostDispatchObserver?
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  let workspacePaneRuntimeCoordinator: WorkspacePaneRuntimeCoordinator
  private let filesRuntimeCoordinator: FilesRuntimeCoordinator
  let gitRuntimeCoordinator: GitRuntimeCoordinator
  let browserRuntimeCoordinator: BrowserRuntimeCoordinator
  let diffRuntimeCoordinator: DiffRuntimeCoordinator
  let sessionLifecycleRuntimeCoordinator: SessionLifecycleRuntimeCoordinator
  private let terminalToolRuntimeReference: TerminalToolRuntimeReference
  let terminalToolRuntimeCoordinator: TerminalToolRuntimeCoordinator
  private let snippetsPresentationState: SnippetsPresentationState
  private(set) var snippets: [Snippet] {
    get {
      workspaceServices.isLocal ? snippetsPresentationState.snippets : forwardedPanels?.snippets.snippets ?? []
    }
    set { snippetsPresentationState.snippets = newValue }
  }
  private(set) var snippetsLoadState: SnippetsPanelLoadState {
    get {
      guard !workspaceServices.isLocal else { return snippetsPresentationState.loadState }
      guard let panels = forwardedPanels, panels.supports(ForwardedWorkspacePanels.snippetsMethods)
      else { return .failed(ForwardedWorkspacePanels.unavailable.reason) }
      return panels.snippets.loadState
    }
    set { snippetsPresentationState.loadState = newValue }
  }
  private var snippetLoadGeneration = 0
  private let refreshSSHProfileSnapshot: @MainActor () -> Void
  private let refreshSSHProfilePaneSnapshot: @MainActor () -> Void
  init(
    localServer: LocalServerService,
    remoteDisplayed: OSAllocatedUnfairLock<Bool>,
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: any ActivityEventSink,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    commandRoutingRuntime: CommandRoutingRuntime,
    workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording,
    workspaceStore: WorkspaceStore,
    workspaceRuntimeAccess: WorkspaceRuntimeAccess,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap,
    terminalMetadataCoordinator: TerminalMetadataCoordinator,
    terminalExitRouter: TerminalExitRouter,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    filePreviewRuntimeStore: FilePreviewRuntimeStore,
    fileTreeRuntimeStore: FileTreeRuntimeStore,
    fileSearchRuntimeStore: FileSearchRuntimeStore,
    gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore,
    gitHubRepositoryStore: GitHubRepositoryStore,
    gitHubOperationCoordinator: GitHubOperationCoordinator,
    gitHubRunCleanup: @escaping GitHubPullRequestMutationService.RunCleanup,
    gitOperationQueue: GitOperationQueue,
    gitRemoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator,
    gitRemoteSyncAuthority: GitRemoteSyncAuthorityAcquiring,
    gitHubHTTPExecutor: any GitHubHTTPExecuting,
    gitHubBackendProvider: @escaping GitHubBackendProvider = { _ in nil },
    gitHubOwnerMutation: GitHubOwnerMutationWorkflow? = nil,
    gitCommandRunner: any GitCommandRunning,
    gitHubRestoration: Task<Void, Error>,
    gitHubWorkflowExecutorReference: GitHubWorkflowExecutorReference,
    gitHubWorkflowLifecycleTestSeam:
      GitHubProductionWorkflowCoordinator.LifecycleTestSeam,
    gitHubReconcileUnresolved: @escaping GitHubWorkflowCoordinator.ReconcileUnresolved,
    gitRefreshCoordinator: GitRefreshCoordinator,
    fileWatchRefreshCoordinator: FileWatchRefreshCoordinator,
    browserRuntimeStore: BrowserRuntimeStore,
    browserExternalURLOpener: BrowserExternalURLOpener,
    browserPasteboardCopyResult: @escaping @Sendable (String) -> Bool,
    browserSearchEngine: BrowserSearchEngine,
    diffRendererRuntimeStore: DiffRendererRuntimeStore,
    diffDocumentProviderFactory: DiffRuntimeCoordinator.DocumentProviderFactory?,
    diffPaneRuntimeDependencies: DiffPaneRuntimeDependencies,
    snippetStore: SnippetStore?,
    serverSnippets: ServerSnippetsRuntime?,
    snippetLoader: @escaping SnippetRuntimeLoader,
    snippets: [Snippet],
    snippetsLoadState: SnippetsPanelLoadState,
    actionDispatcher: ActionDispatcher,
    localControlRuntimeIdentity: LocalControlRuntimeIdentity,
    localControlEndpoint: LocalControlEndpointLifecycle?,
    localPortDiscoveryStore: LocalPortDiscoveryStore,
    commandUsageStore: CommandUsageStore,
    usageScoreCache: CommandUsageScoreCache,
    commandPaletteController: CommandPaletteController,
    focusTransitionCoordinator: FocusTransitionCoordinator,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?,
    nvimRPCClient: any NvimRPCClient,
    postDispatchObserver: ActionPostDispatchObserver?,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?,
    terminalContextProviderStore: TerminalContextProviderStore = TerminalContextProviderStore(),
    paneKeyboardFocusState: PaneKeyboardFocusState,
    pendingBrowserWebViewFocusRequests: PendingBrowserWebViewFocusRequests,
    browserAddressFocusRegistry: BrowserAddressFieldFocusRegistry,
    tmuxIdentityRegistry: TmuxIdentityRegistry = TmuxIdentityRegistry(),
    tmuxContextProvider: TmuxContextProvider = TmuxContextProvider(),
    tmuxNow: @escaping @MainActor @Sendable () -> Date = { Date() },
    tmuxProviderRefreshWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool = {
      semaphore, timeout in
      semaphore.wait(timeout: .now() + timeout) == .success
    },
    refreshSSHProfileSnapshot: @escaping @MainActor () -> Void,
    refreshSSHProfilePaneSnapshot: @escaping @MainActor () -> Void
  ) {
    let terminalReference = TerminalToolRuntimeReference()
    self.localServer = localServer
    remoteServers = RemoteServersRuntime(client: localServer.client, displayedFlag: remoteDisplayed)
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.commandRoutingRuntime = commandRoutingRuntime
    self.workspaceTabLifecycleRecorder = workspaceTabLifecycleRecorder
    self.workspaceStore = workspaceStore
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.terminalMetadataCoordinator = terminalMetadataCoordinator
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.filePreviewRuntimeStore = filePreviewRuntimeStore
    self.fileTreeRuntimeStore = fileTreeRuntimeStore
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
    self.gitFocusedRepoRuntimeStore = gitFocusedRepoRuntimeStore
    self.gitHubRepositoryStore = gitHubRepositoryStore
    self.gitHubOperationCoordinator = gitHubOperationCoordinator
    self.gitHubRunCleanup = gitHubRunCleanup
    self.gitOperationQueue = gitOperationQueue
    self.gitHubHTTPExecutor = gitHubHTTPExecutor
    self.gitHubBackendProvider = gitHubBackendProvider
    self.gitHubOwnerMutation = gitHubOwnerMutation
    self.gitCommandRunner = gitCommandRunner
    self.gitHubRestoration = gitHubRestoration
    self.gitHubWorkflowExecutorReference = gitHubWorkflowExecutorReference
    self.gitHubWorkflowLifecycleTestSeam = gitHubWorkflowLifecycleTestSeam
    self.gitHubReconcileUnresolved = gitHubReconcileUnresolved
    self.fileWatchRefreshCoordinator = fileWatchRefreshCoordinator
    self.browserRuntimeStore = browserRuntimeStore
    self.browserExternalURLOpener = browserExternalURLOpener
    self.browserPasteboardCopyResult = browserPasteboardCopyResult
    self.diffRendererRuntimeStore = diffRendererRuntimeStore
    self.snippetStore = snippetStore
    self.serverSnippets = serverSnippets
    self.snippetLoader = snippetLoader
    self.snippetsPresentationState = SnippetsPresentationState(
      snippets: snippets, loadState: snippetsLoadState)
    self.refreshSSHProfileSnapshot = refreshSSHProfileSnapshot
    self.refreshSSHProfilePaneSnapshot = refreshSSHProfilePaneSnapshot
    self.actionDispatcher = actionDispatcher
    self.localControlRuntimeIdentity = localControlRuntimeIdentity
    self.localPortDiscoveryStore = localPortDiscoveryStore
    self.commandUsageStore = commandUsageStore
    self.usageScoreCache = usageScoreCache
    self.commandPaletteController = commandPaletteController
    self.focusTransitionCoordinator = focusTransitionCoordinator
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.nvimRPCClient = nvimRPCClient
    self.postDispatchObserver = postDispatchObserver
    self.workspaceTabMutationObserver = workspaceTabMutationObserver
    self.workspaceProjectionInvalidationObserver = workspaceProjectionInvalidationObserver
    self.workspacePaneRuntimeCoordinator = WorkspacePaneRuntimeCoordinator(
      workspaceStore: workspaceStore, workspaceRuntimeAccess: workspaceRuntimeAccess,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      terminalRuntimeBootstrap: terminalRuntimeBootstrap, terminalExitRouter: terminalExitRouter,
      bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
      paneKeyboardFocusState: paneKeyboardFocusState,
      workspaceProjectionInvalidationObserver: workspaceProjectionInvalidationObserver
    )

    self.filesRuntimeCoordinator = FilesRuntimeCoordinator(
      workspaceStore: workspaceStore, filePreviewRuntimeStore: filePreviewRuntimeStore,
      fileTreeRuntimeStore: fileTreeRuntimeStore, fileSearchRuntimeStore: fileSearchRuntimeStore,
      fileWatchRefreshCoordinator: fileWatchRefreshCoordinator,
      refreshWorkspaceProjection: { workspaceProjectionInvalidationObserver?() }
    )
    self.gitRuntimeCoordinator = GitRuntimeCoordinator(
      workspaceStore: workspaceStore, gitFocusedRepoRuntimeStore: gitFocusedRepoRuntimeStore,
      refreshCoordinator: gitRefreshCoordinator,
      bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder, activityEventStore: activityEventStore,
      remoteSyncWorkflowCoordinator: gitRemoteSyncWorkflowCoordinator,
      acquireRemoteSyncAuthority: gitRemoteSyncAuthority
    )
    self.browserRuntimeCoordinator = BrowserRuntimeCoordinator(
      workspaceStore: workspaceStore,
      bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
      browserRuntimeStore: browserRuntimeStore,
      pendingWebViewFocusRequests: pendingBrowserWebViewFocusRequests,
      addressFocusRegistry: browserAddressFocusRegistry,
      sessionPersistenceCoordinator: sessionPersistenceCoordinator
    )
    self.diffRuntimeCoordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore,
      runtimeStore: diffRendererRuntimeStore,
      documentProviderFactory: diffDocumentProviderFactory,
      diffPaneRuntimeDependencies: diffPaneRuntimeDependencies,
      sessionPersistenceCoordinator: sessionPersistenceCoordinator,
      bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
      refreshWorkspaceProjection: { workspaceProjectionInvalidationObserver?() }
    )
    commandRoutingRuntime.diffCommentKeyboardOwnership.owns = {
      [weak diffRuntimeCoordinator] event in
      diffRuntimeCoordinator?.ownsCommentEditorKeyEquivalent(event) ?? false
    }
    self.sessionLifecycleRuntimeCoordinator = SessionLifecycleRuntimeCoordinator(
      localControlEndpoint: localControlEndpoint,
      fileWatchRefreshCoordinator: fileWatchRefreshCoordinator,
      fileSearchRuntimeStore: fileSearchRuntimeStore,
      sessionPersistenceCoordinator: sessionPersistenceCoordinator,
      localControlRuntimeIdentity: localControlRuntimeIdentity, workspaceStore: workspaceStore,
      gitRuntimeCoordinator: gitRuntimeCoordinator,
      diffRuntimeCoordinator: diffRuntimeCoordinator
    )
    self.terminalToolRuntimeReference = terminalReference
    self.terminalToolRuntimeCoordinator = TerminalToolRuntimeCoordinator(
      workspacePaneRuntimeCoordinator: workspacePaneRuntimeCoordinator,
      gitRuntimeCoordinator: gitRuntimeCoordinator,
      runtimeTraceRecorder: runtimeTraceRecorder, localPortDiscoveryStore: localPortDiscoveryStore,
      commandPaletteController: commandPaletteController, nvimRPCClient: nvimRPCClient,
      localControlRuntimeIdentity: localControlRuntimeIdentity, workspaceStore: workspaceStore,
      terminalContextProviderStore: terminalContextProviderStore,
      tmuxIdentityRegistry: tmuxIdentityRegistry, tmuxContextProvider: tmuxContextProvider,
      terminalMetadataCoordinator: terminalMetadataCoordinator,
      tmuxNow: tmuxNow, tmuxProviderRefreshWait: tmuxProviderRefreshWait,
      focusPane: terminalReference.focusPane,
      scheduleFileTreeReconcile: terminalReference.scheduleFileTreeReconcile,
      scheduleGitFocusedRepoReconcile: terminalReference.scheduleGitFocusedRepoReconcile,
      refreshActionContext: terminalReference.refreshActionContext,
      dispatchObservedAction: terminalReference.dispatchObservedAction
    )
    terminalReference.bind(to: self)
    workspacePaneRuntimeCoordinator.onSelectedWorkspaceChanged = { [weak self] in
      guard !SessionPersistenceCoordinator.isReplayingAction else { return }
      self?.focusSelectedLocalWorkspacePane()
    }
    remoteServers.prepareUploadPicker = { [weak self] graph, request, context in
      self?.prepareUploadPicker(request, context: context, owner: graph)
    }
    remoteServers.onLocalWorkspaceDisplayChanged = { [weak self, weak fileSearchRuntimeStore] displayed in
      fileSearchRuntimeStore?.setLocalWorkspaceDisplayed(displayed)
      self?.observeOwnerComposerTabs()
    }
    gitFocusedRepoRuntimeStore.didUpdateResolvedContext = { [weak self] context in
      guard let self else { return }
      let workflow = gitHubWorkflowCoordinator
      let targetID = workflow.captureLocalContext(context)
      guard currentPullRequestRefresh?.targetID != targetID else { return }
      currentPullRequestRefresh?.task.cancel()
      currentPullRequestRefresh = (targetID, Task { [weak self] in
        guard await workflow.refreshCapturedCurrentPullRequest(targetID: targetID),
          !Task.isCancelled, let self, remoteServers.routedActionTarget.isLocal
        else { return }
        self.commandPaletteController.refreshResultsIfOpen()
      })
    }
  }
}

extension IbudoRuntime {
  func refreshSSHProfiles() {
    refreshSSHProfileSnapshot()
  }

  func refreshSSHProfilePaneProjection() {
    refreshSSHProfilePaneSnapshot()
  }
  @discardableResult
  func createWorkspace(name: String? = nil) -> WorkspaceStoreCreateResult {
    workspacePaneRuntimeCoordinator.createWorkspace(name: name) {
      scheduleSelectedWorkspaceActivationReconciles()
      refreshSSHProfilePaneProjection()
    }
  }

  @discardableResult
  func selectWorkspace(_ id: WorkspaceID) -> WorkspaceStoreSelectResult {
    workspacePaneRuntimeCoordinator.selectWorkspace(id) {
      scheduleSelectedWorkspaceActivationReconciles()
      refreshSSHProfilePaneProjection()
    }
  }

  @discardableResult
  func renameWorkspace(_ id: WorkspaceID, name: String) -> WorkspaceStoreRenameResult {
    workspacePaneRuntimeCoordinator.renameWorkspace(id, name: name)
  }

  func hasPendingBrowserWebViewFocus(for paneID: PaneContentID) -> Bool {
    browserRuntimeCoordinator.hasPendingWebViewFocus(for: paneID)
  }

  func attemptPendingBrowserWebViewFocus(for paneID: PaneContentID) -> BrowserWebViewFocusOutcome? {
    browserRuntimeCoordinator.attemptPendingWebViewFocus(
      for: paneID
    )
  }

  func openSnippetEditor(_ snippet: Snippet, sendIntent: @MainActor @Sendable (Snippet) -> Void) {
    ensureSelectedSnippetsSidebarVisible()
    sendIntent(snippet)
  }

  private func ensureSelectedSnippetsSidebarVisible() {
    let store = selectedWorkspaceTabStore
    guard store.showSidebarMode(.snippets, for: store.selectedTabID) else {
      return
    }

    let action = ActionRequest(id: "workspace_tab.show_snippets_sidebar")
    workspaceTabMutationObserver?(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: action,
        result: .succeeded(ActionDispatchReceipt(actionID: action.id))
      ))
    scheduleFileTreeRuntimeReconcile()
  }

  private func scheduleSelectedWorkspaceActivationReconciles() {
    remoteServers.cancelPendingDisplayRestore()
    scheduleFilePreviewRuntimeReconcile()
    scheduleFileTreeRuntimeReconcile()
    scheduleGitFocusedRepoRuntimeReconcile()
  }
  func waitForPendingCommandUsageWrites() async {
    await usageScoreCache.waitForPendingWrites()
  }

  func waitForPendingCommandUsageLoad() async {
    await usageScoreCache.waitForPendingLoad()
  }
  func reconcileFilePreviewRuntimes() async {
    await filesRuntimeCoordinator.reconcileFilePreviewRuntimes(
      currentActionContext: { [weak self] in self?.currentActionContextSnapshot() },
      paneOwner: { [weak self] paneID in self?.paneOwner(for: paneID) }
    )
  }

  func scheduleFilePreviewRuntimeReconcile(previewWatchOnly: Bool = false) {
    filesRuntimeCoordinator.scheduleFilePreviewRuntimeReconcile(
      previewWatchOnly: previewWatchOnly,
      currentActionContext: { [weak self] in self?.currentActionContextSnapshot() },
      paneOwner: { [weak self] paneID in self?.paneOwner(for: paneID) }
    )
  }

  func configureSharedComposerComments(_ binding: ManagedSSHServerBootstrap) {
    filesRuntimeCoordinator.configureSharedComments(binding.sharedComposerComments)
    diffRuntimeCoordinator.sharedComments = { _ in binding.sharedComposerComments() }
    if let service = binding.composerService {
      composerCommentObserver = ComposerCommentObserver(
        service: service, workspaceStore: workspaceStore,
        didChange: { [weak self] in
          self?.workspaceProjectionInvalidationObserver?()
          self?.commandPaletteController.refreshResultsIfOpen()
        })
      observeOwnerComposerTabs()
    }
  }

  func reconcileFileTreeRuntimes() async {
    await terminalToolRuntimeCoordinator.preparePanelContext()
    await filesRuntimeCoordinator.reconcileFileTreeRuntimes(
      currentActionContext: { [weak self] in self?.currentActionContextSnapshot() },
      paneOwner: { [weak self] paneID in self?.paneOwner(for: paneID) }
    )
  }

  func selectFileTreeEntry(_ entryID: FileTreeEntryID?, tabID: WorkspaceTabID? = nil) {
    if tabID == nil, !workspaceServices.isLocal {
      forwardedFiles?.tree.select(entryID)
      return
    }
    filesRuntimeCoordinator.selectFileTreeEntry(
      entryID,
      tabID: tabID,
      selectedTabID: workspaceTabStore.selectedTabID
    )
  }

  func fileTreePanelPresentation(tabID: WorkspaceTabID? = nil) -> FileTreePanelPresentation {
    if tabID == nil, !workspaceServices.isLocal {
      return forwardedFiles?.tree.presentation() ?? ForwardedFilesRuntime.unavailablePresentation
    }
    _ = remoteToolRevision.value
    var presentation = filesRuntimeCoordinator.fileTreePanelPresentation(
      tabID: tabID,
      selectedTabID: workspaceTabStore.selectedTabID
    )
    let context = tabID.flatMap { actionContext(tabID: $0) } ?? currentActionContextSnapshot()
    if let root = presentation.state.rootContext, root.isRemote {
      presentation.uploadProfileID =
        terminalRuntimeRegistry.uploadSessionOptions()
        .first { $0.id == root.sourcePaneContentID }?.profileID
    }
    presentation.remoteHelperRetryAvailable = actionDispatcher.canDispatch(
      ActionRequest(id: "ssh.retry_remote_helper"), context: context)
    if let root = presentation.state.rootContext {
      presentation.offerNvimOpen(
        root.isRemote
          ? SSHPaletteFileSource.localNvimPayload(in: context)
          : ordinaryTerminalTools?.nvimFilePayload(in: context),
        context: context)
    }
    return presentation
  }

  func fileTreePanelSearchSnapshot(tabID: WorkspaceTabID? = nil) -> FileTreePanelSearchSnapshot? {
    fileTreePanelPresentation(tabID: tabID).searchSnapshot
  }

  func updateFileTreePanelSearchQuery(
    _ query: FileSearchQuery,
    expectedIdentity: FileTreePanelSearchIdentity
  ) {
    if !workspaceServices.isLocal {
      forwardedFiles?.tree.updateSearch(query, identity: expectedIdentity)
      return
    }
    filesRuntimeCoordinator.updateFileTreePanelSearchQuery(
      query,
      expectedIdentity: expectedIdentity,
      selectedTabID: workspaceTabStore.selectedTabID
    )
  }

  func scheduleFileTreeRuntimeReconcile() {
    scheduleFilePreviewRuntimeReconcile()
    Task { @MainActor [weak self] in
      guard let self else { return }
      await terminalToolRuntimeCoordinator.preparePanelContext()
      filesRuntimeCoordinator.scheduleFileTreeRuntimeReconcile(
        currentActionContext: { [weak self] in self?.currentActionContextSnapshot() },
        paneOwner: { [weak self] paneID in self?.paneOwner(for: paneID) }
      )
    }
  }

  func reconcileGitFocusedRepoRuntime() async {
    diffRuntimeCoordinator.reconcileCommentSources()
    await terminalToolRuntimeCoordinator.preparePanelContext()
    diffRuntimeCoordinator.reconcileCommentSources()
    await gitRuntimeCoordinator.reconcileFocusedRepoRuntime(
      context: currentActionContextSnapshot()
    )
    gitRuntimeCoordinator.scheduleRepositoryRecheck(context: currentActionContextSnapshot()) {
      [weak self] in await self?.reconcileGitFocusedRepoRuntime()
    }
  }

  func scheduleGitFocusedRepoRuntimeReconcile() {
    Task { @MainActor in
      await reconcileGitFocusedRepoRuntime()
    }
  }

  /// Palette git rows read the repo captured at open, so a refresh swaps the fresh repo state into
  /// the open palette. Forwarded palettes rebuild their context on every search and repaint from
  /// the store's own update notification.
  func refreshGitForOpenPalette() async {
    switch workspaceServices {
    case .local:
      guard let opened = commandPaletteController.openedContext,
        await gitRuntimeCoordinator.refreshForPalette(
          context: opened, reconcile: { [weak self] in await self?.reconcileGitFocusedRepoRuntime() })
      else { return }
      guard let opened = commandPaletteController.openedContext else { return }
      commandPaletteController.refreshResultsIfOpen(
        updatingRepo: gitRuntimeCoordinator.actionContextWithRepoContext(opened).repo)
    case .forwarded(let graph):
      await graph.git?.refreshForPalette()
    case .unavailable:
      break
    }
  }

  func selectGitRepository(_ repositoryID: GitRepositoryID, context: ActionContextSnapshot) async {
    guard let tabID = context.workspaceTab?.id,
      let model = gitFocusedRepoRuntimeStore.model(for: tabID),
      gitFocusedRepoRuntimeStore.actionContext(context, matches: model)
    else { return }
    await model.selectRepository(repositoryID)
    await reconcileGitFocusedRepoRuntime()
  }

  func selectGitPanelTab(_ tab: GitPanelTab, context: ActionContextSnapshot) {
    guard
      gitFocusedRepoRuntimeStore.selectPanelTab(
        tab == .history ? .history : .diff,
        context: context
      ) == .succeeded
    else {
      return
    }
    scheduleGitFocusedRepoRuntimeReconcile()
  }

  func openDiffPaneFromFocusedGitContext(
    actionContext: ActionContextSnapshot,
    selectedFile: String? = nil
  ) -> GitActionResult {
    gitRuntimeCoordinator.openDiffPaneFromFocusedContext(
      actionContext: actionContext,
      selectedFile: selectedFile,
      tabStore: { tabID in
        self.tabStore(containing: tabID)
      },
      focusPane: { paneID, tabID, context in
        _ = focusPaneKeyboardOwner(
          paneID,
          tabID: tabID,
          context: context,
          reason: .paneFocusAction
        )
      },
      activateFile: { paneID, path in
        diffRuntimeCoordinator.activateDiffFile(path, for: paneID)
      }
    )
  }

  func openNativeGitDiff(
    actionContext: ActionContextSnapshot,
    targetID: String,
    stash: Bool
  ) async -> GitActionResult {
    let currentActionContext = { @MainActor in self.currentActionContextSnapshot() }
    let tabStore = { @MainActor (tabID: WorkspaceTabID) in self.tabStore(containing: tabID) }
    let focusPane = {
      @MainActor (paneID: PaneContentID, tabID: WorkspaceTabID, context: ActionContextSnapshot) in
      _ = self.focusPaneKeyboardOwner(
        paneID,
        tabID: tabID,
        context: context,
        reason: .paneFocusAction
      )
    }
    if stash {
      return await gitRuntimeCoordinator.openNativeStashDiff(
        actionContext: actionContext,
        targetID: targetID,
        currentActionContext: currentActionContext,
        tabStore: tabStore,
        focusPane: focusPane,
        registerUserReadIntent: {
          self.diffRuntimeCoordinator.registerCapturedUserReadIntent($1, for: $0)
        }
      )
    }
    return await gitRuntimeCoordinator.openNativeCommitDiff(
      actionContext: actionContext,
      targetID: targetID,
      currentActionContext: currentActionContext,
      tabStore: tabStore,
      focusPane: focusPane,
      registerUserReadIntent: {
        self.diffRuntimeCoordinator.registerCapturedUserReadIntent($1, for: $0)
      }
    )
  }

  func recordDiffPaneCaptureUnavailable(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext? = nil,
    unavailable: ActionUnavailable = GitActionHandlers.missingResolvedRepo()
  ) {
    gitRuntimeCoordinator.recordDiffPaneCaptureUnavailable(
      actionContext: actionContext,
      resolvedContext: resolvedContext,
      unavailable: unavailable
    )
  }

  func scheduleFileWatchSubscriptionReconcile() {
    filesRuntimeCoordinator.scheduleFileWatchSubscriptionReconcile(
      currentActionContext: { self.currentActionContextSnapshot() },
      paneOwner: { paneID in self.paneOwner(for: paneID) }
    )
  }

  func reconcileFileWatchSubscriptions() async {
    await filesRuntimeCoordinator.reconcileFileWatchSubscriptions(
      currentActionContext: { [weak self] in self?.currentActionContextSnapshot() },
      paneOwner: { [weak self] paneID in self?.paneOwner(for: paneID) }
    )
  }

  func reconcilePreviewFileWatchSubscription() async {
    await filesRuntimeCoordinator.reconcilePreviewFileWatchSubscription(
      currentActionContext: { [weak self] in self?.currentActionContextSnapshot() },
      paneOwner: { [weak self] paneID in self?.paneOwner(for: paneID) }
    )
  }

  func drainFileWatchRefreshCoordinator() async {
    await filesRuntimeCoordinator.drainFileWatchRefreshCoordinator()
  }

  func filePreviewPaneContentRenderer(
    composerProjection: @escaping @MainActor (WorkspaceTabID) -> WorkspaceTabComposerProjection? = {
      _ in nil
    }
  ) -> (PaneContentRenderRequest) -> AnyView {
    filesRuntimeCoordinator.filePreviewPaneContentRenderer(
      composerProjection: composerProjection
    ) { [weak self] actionRequest in
      guard let self else {
        return .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"
          ))
      }
      let context = currentActionContext()
      let result = commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
        actionRequest
      ) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          actionRequest,
          context: context,
          runtime: commandRoutingRuntime,
          source: "file_preview_pane"
        )
      }
      postDispatchObserver?(actionRequest, result)
      return result
    }
  }

  /// Runs a Diff pane toolbar button's action through the same dispatch as the Git sidebar,
  /// so an action that asks for confirmation shows its prompt.
  func dispatchDiffPaneToolbarAction(_ request: ActionRequest) -> ActionDispatchResult {
    let context = currentActionContext()
    let tracing = appActionTraceContext(runtime: self, recorder: AppLifecycleLogger.shared)
    if let result = dispatchGitPanelActionIfAsync(
      request, context: context, runtime: self, tracing: tracing)
    {
      return result
    }
    let result = commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request, context: context, runtime: commandRoutingRuntime, source: "diff_pane",
        tracing: tracing)
    }
    if workspaceServices.isLocal { postDispatchObserver?(request, result) }
    return result
  }

  func refreshSnippets() {
    if let serverSnippets {
      serverSnippets.didChange = { [weak self, weak serverSnippets] in
        guard let self, let serverSnippets else { return }
        self.snippets = serverSnippets.snippets
        self.snippetsLoadState = serverSnippets.loadState
        self.commandPaletteController.refreshResultsIfOpen()
        self.workspaceProjectionInvalidationObserver?()
      }
      serverSnippets.refresh()
      return
    }
    snippetLoadGeneration += 1
    do {
      snippets = try snippetStore?.listSnippets() ?? []
      snippetsLoadState = .idle
    } catch {
      snippets = []
      snippetsLoadState = .failed("Could not load snippets.")
    }
    commandPaletteController.refreshResultsIfOpen()
  }

  func scheduleInitialSnippetsLoad() {
    guard snippetsLoadState == .loading else {
      return
    }
    if serverSnippets != nil { refreshSnippets() } else { scheduleSnippetsLoad() }
  }

  private func scheduleSnippetsLoad() {
    snippetLoadGeneration += 1
    let generation = snippetLoadGeneration
    let loader = snippetLoader
    Task.detached(priority: .utility) {
      let result: Result<[Snippet], Error>
      do {
        result = .success(try await loader())
      } catch {
        result = .failure(error)
      }
      await MainActor.run {
        self.applySnippetLoadResult(result, generation: generation)
      }
    }
  }

  private func applySnippetLoadResult(
    _ result: Result<[Snippet], Error>,
    generation: Int
  ) {
    guard snippetLoadGeneration == generation else {
      return
    }
    switch result {
    case .success(let loadedSnippets):
      snippets = loadedSnippets
      snippetsLoadState = .idle
    case .failure:
      snippets = []
      snippetsLoadState = .failed("Could not load snippets.")
    }
    commandPaletteController.refreshResultsIfOpen()
  }
}
