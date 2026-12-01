import AppKit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(WorkspaceLifecycle) @_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI
import os

/// Owns the workspace, layout writer and pane runtimes for one forwarded installation.
@MainActor
final class ForwardedWorkspaceGraph {
  static let unsupportedAction = ActionUnavailable(
    reason: "Not available in a remote workspace yet",
    diagnosticCode: "remote_workspace_unsupported")
  static let offlineAction = ActionUnavailable(
    reason: "Remote server offline. Reconnect to change its layout.",
    diagnosticCode: "remote_workspace_offline")

  static let gitUnavailable = ActionUnavailable(
    reason: "Git is unavailable on this remote server.",
    diagnosticCode: "remote_workspace_git_unavailable")

  var ownsDisplayedGit: @MainActor () -> Bool = { false }
  private(set) var git: ForwardedGitRuntime?

  let id = UUID()
  let serverID: String
  let handshake: ServerHandshake
  let serviceClient: ServerServiceClient
  lazy var managedSSHService = ServerSSHService(client: serviceClient)
  let githubPersistence: GitHubPersistenceAdapter?
  var openGitHubURL: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
  var githubDidChange: @MainActor () -> Void = {}
  var composerDidChange: @MainActor () -> Void = {}
  var notifyComposerFailure: @MainActor (String) -> Void = ComposerActionHandlers.presentSendFailure
  var composerFocus: (tabID: WorkspaceTabID, paneID: PaneContentID)?
  private let composerRemovalQueue: ComposerCommentRemovalQueue?
  private(set) lazy var composerCommentObserver: ComposerCommentObserver? =
    ServerComposerService.methods.isSubset(of: handshake.info.methods)
      ? ComposerCommentObserver(
        service: composerService, workspaceStore: workspaceStore, removalQueue: composerRemovalQueue,
        didChange: { [weak self] in
        self?.refreshProjection()
        self?.composerDidChange()
      }, report: { [weak self] message in self?.notifyComposerFailure(message) }) : nil
  lazy var panels = ForwardedWorkspacePanels(graph: self)
  lazy var files = ForwardedFilesRuntime(graph: self)
  lazy var tools = ForwardedToolsRuntime(graph: self)
  let workspaceStore: WorkspaceStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  var prepareUploadPicker: @MainActor (ActionRequest, ActionContextSnapshot) -> (@MainActor () -> Void)? = {
    _, _ in nil
  }
  let surfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
  let terminalBootstrap: TerminalRuntimeBootstrap
  let sessionWriter: ServerSessionPersistence
  private let browserWebViewFactory: any BrowserWebViewFactory
  private let browserSearchEngine: BrowserSearchEngine
  private let focus = PaneKeyboardFocusState()
  private(set) var focusRevision: UInt64 = 0
  private let trace: RuntimeTraceRecorder
  private let lifecycle: WorkspaceTabTraceRecorder
  private let restoredWindow: RestoredSessionWindow?
  private let terminateDetachedTerminal: @MainActor (PaneContentID) -> Void
  private let onReconnect: @MainActor () -> Void
  private(set) var retired = false
  private var suspended = false
  private var isRoutedPaneClose = false
  private var managedSSHWorkspaceID: WorkspaceID?
  private var managedSSHResumeTask: Task<Void, Never>?
  // A tab whose surface does not exist yet realizes preview focus once the surface is made.
  private var pendingPreviewFocus: (paneID: PaneContentID, tabID: WorkspaceTabID)?
  private static let focusLogger = Logger(subsystem: "com.ibudo.app", category: "TerminalFocus")

  private(set) lazy var browser = BrowserRuntimeComposition.makeAssembly(
    inputs: .init(
      webViewFactory: browserWebViewFactory, profileDataStoreProvider: .init(),
      searchEngine: browserSearchEngine, addressFocusRegistry: .init(),
      pasteboardCopyResult: { text in
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
      },
      externalOpenURL: { NSWorkspace.shared.open($0) }, runtimeFocusSuppressionOverride: nil,
      focusRetryScheduler: BrowserFocusDispatchRetryScheduler()),
    trace: trace
  ) { [weak self] paneID, context in
    guard let self, servicesAvailable else { return }
    BrowserRuntimeComposition.updateContext(
      paneID: paneID, browserContext: context, workspaceStore: workspaceStore,
      surfaceRegistry: surfaceRegistry, persistence: sessionPersistenceCoordinator)
  }

  private(set) lazy var browserCoordinator = BrowserRuntimeCoordinator(
    workspaceStore: workspaceStore, bonsplitWorkspaceTabSurfaceRegistry: surfaceRegistry,
    browserRuntimeStore: browser.runtimeStore,
    pendingWebViewFocusRequests: browser.pendingWebViewFocusRequests,
    addressFocusRegistry: browser.addressFocusRegistry,
    sessionPersistenceCoordinator: sessionPersistenceCoordinator,
    canRecordRuntimeFailure: { [weak self] in self?.servicesAvailable == true })

  var servicesAvailable: Bool {
    !retired && !suspended && sessionPersistenceCoordinator.acceptsStructuralActions
  }

  private lazy var projection = WorkspaceTabActionContextProjection(
    selectedTabStore: { [workspaceStore] in workspaceStore.selectedTabStore },
    tabStoreForTab: { [workspaceStore] in workspaceStore.workspace(containingTabID: $0)?.tabStore },
    bonsplitSurfaceRegistry: surfaceRegistry,
    selectedWorkspaceContext: workspaceStore.selectedWorkspaceActionContext,
    workspaceContextForTabID: workspaceStore.workspaceActionContext(containingTabID:),
    workspaceSwitcherModelProvider: { [workspaceStore] in workspaceStore.workspaceSwitcherModel() },
    dispatchAction: { [weak self] request, confirmation in
      self?.dispatch(request, confirmation: confirmation) ?? .unavailable(Self.offlineAction)
    }).withComposerSourceAvailability { [weak self] comment, tabID in
      self?.composerCommentSourceIsAvailable(comment, tabID: tabID) == true
    }

  private lazy var runtimeAccess = WorkspaceRuntimeAccess(
    workspaceStore: workspaceStore, bonsplitSurfaceRegistry: surfaceRegistry,
    terminalContextProviders: { TerminalContextProviderStore().snapshot() })

  private(set) lazy var terminalMetadata = TerminalMetadataCoordinator(
    workspaceTabStore: workspaceStore.selectedTabStore,
    terminalRuntimeRegistry: terminalRuntimeRegistry,
    policy: TerminalMetadataPolicy(homeDirectory: handshake.info.home),
    paneOwnerProvider: { [workspaceStore] in
      workspaceStore.workspace(containingPaneContentID: $0)
    },
    selectedWorkspaceTabStoreProvider: { [workspaceStore] in workspaceStore.selectedTabStore },
    onSessionMetadataChanged: { [weak self] in
      guard let self, servicesAvailable else { return }
      sessionPersistenceCoordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    },
    onProjectionInvalidated: { [weak self] in self?.refreshProjection() },
    onTerminalWorkingDirectoryReported: { [weak self] _, _, didMutateStore in
      guard let self, didMutateStore else { return }
      git?.scheduleReconcile()
      files.reconcile()
    },
    syncVisiblePaneContent: { [surfaceRegistry] tab, pane in
      surfaceRegistry.surface(for: tab)?.updatePaneContent(pane)
    })

  private lazy var terminalExitRouter = TerminalExitRouter(
    store: workspaceStore.selectedTabStore, registry: terminalRuntimeRegistry,
    bootstrap: terminalBootstrap, bonsplitSurfaceRegistry: surfaceRegistry,
    lastPaneExitPolicy: handshake.info.whenLastPaneExits ?? .default, runtimeTraceRecorder: trace,
    fallbackCWD: handshake.info.home,
    paneOwnerProvider: { [workspaceStore] in workspaceStore.workspace(containingPaneContentID: $0)
    },
    selectedWorkspaceTabStoreProvider: { [workspaceStore] in workspaceStore.selectedTabStore },
    workspaceTabMutationObserver: { [weak self] notification in
      self?.sessionPersistenceCoordinator.recordWorkspaceTabStoreMutation(notification)
      self?.refreshProjection()
    },
    focusPane: { [weak self] paneID, tabID in _ = self?.claimFocus(paneID, in: tabID) })

  private(set) lazy var workspaceActions = WorkspacePaneRuntimeCoordinator(
    workspaceStore: workspaceStore, workspaceRuntimeAccess: runtimeAccess,
    terminalRuntimeRegistry: terminalRuntimeRegistry, terminalRuntimeBootstrap: terminalBootstrap,
    terminalExitRouter: terminalExitRouter, bonsplitWorkspaceTabSurfaceRegistry: surfaceRegistry,
    paneKeyboardFocusState: focus,
    workspaceProjectionInvalidationObserver: { [weak self] in self?.refreshProjection() },
    terminateDetachedForwardedTerminal: terminateDetachedTerminal,
    requiresManagedSSHDeletionConfirmation: true)

  private(set) var actionRegistry: ActionRegistry
  private(set) lazy var sessionPersistenceCoordinator = SessionPersistenceCoordinator(
    sessionStore: nil, serverSessionPersistence: sessionWriter,
    writeSnapshotProvider: { [workspaceStore] in
      SessionPersistenceWriteSnapshot(workspaceStore: workspaceStore)
    },
    actionRegistry: actionRegistry,
    paneSurfaceForTab: surfaceRegistry.surface(for:),
    windowMetadataProvider: { [restoredWindow] in
      let frame = restoredWindow?.frame.map {
        SessionWindowFramePayloadV1(
          x: $0.origin.x, y: $0.origin.y, width: $0.width, height: $0.height)
      }
      return SessionPersistenceWindowSnapshotContext(
        windowID: restoredWindow?.id ?? "main-window",
        metadata: SessionWindowMetadata(
          frame: frame, isMiniaturized: restoredWindow?.isMiniaturized ?? false,
          isFullscreen: restoredWindow?.isFullscreen ?? false))
    },
    runtimeTraceRecorder: trace, startsPreservingStartupRows: true)

  init(
    handshake: ServerHandshake, service: ServerSessionService, layout: ServerSessionService.ReadResult,
    viewStateRoot: URL, configuration: ConfigurationBootstrapResult?,
    trace: RuntimeTraceRecorder, adapter: TerminalRuntimeAdapter,
    onWriteFailure: @escaping (Error) -> Void,
    onReconnect: @escaping @MainActor () -> Void,
    browserWebViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    paneContentIDGenerator: PaneContentIDGenerator = .uuid(), serverConnection: ServerConnection? = nil,
    clientDatabase: AppDatabase? = nil, composerRemovalQueue: ComposerCommentRemovalQueue? = nil,
    replacing previous: ForwardedWorkspaceGraph? = nil
  ) throws {
    self.composerRemovalQueue = composerRemovalQueue
    serverID = service.serverID
    self.handshake = handshake
    serviceClient = service.client
    githubPersistence = clientDatabase.map {
      GitHubRuntimePersistenceComposition.make(
        configuration, $0, installationID: handshake.cursor.identity.serverID,
        usesLegacyJournal: false)
    }
    let home = handshake.info.home
    self.trace = trace
    self.onReconnect = onReconnect
    self.browserWebViewFactory = browserWebViewFactory
    browserSearchEngine = configuration?.config.browser.defaultSearchEngine ?? .default
    lifecycle = WorkspaceTabTraceRecorder(runtimeTraceRecorder: trace)
    terminalRuntimeRegistry = TerminalRuntimeRegistry(adapter: adapter)
    terminateDetachedTerminal = { paneID in
      (adapter as? TerminalChildTerminatingAdapter)?.terminateChild(paneID)
    }
    terminalBootstrap = TerminalRuntimeBootstrap(
      registry: terminalRuntimeRegistry, defaultTerminalCWD: home,
      runtimeTraceRecorder: trace, configuration: configuration,
      configResolver: TerminalConfigRuntimeBridge().resolve, isForwarded: true)
    let viewState = SessionViewStateStore(root: viewStateRoot, serverID: service.serverID)
    sessionWriter = ServerSessionPersistence(
      service: service, revision: layout.sessionRevision,
      owner: .forwarded(onWriteFailure: onWriteFailure), viewState: viewState)
    sessionWriter.bindTerminalLifecycle(
      bootstrap: terminalBootstrap, registry: terminalRuntimeRegistry, connection: serverConnection)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: home, usesReportedCWDForRelaunch: false)
      .plan(from: viewState.load(layout.snapshot.storageRows), restoreOnStartup: .lastSession)
    restoredWindow = plan.window
    let launchState = AppShellRestorer.makeWorkspaceStoreLaunchState(
      RuntimeLaunchWorkspaceStoreInputs(
        restorePlan: plan, workspaceIDGenerator: .uuid(), workspaceTabIDGenerator: .uuid(),
        paneContentIDGenerator: paneContentIDGenerator, defaultTerminalCWD: home,
        workspaceTabLifecycleRecorder: lifecycle, runtimeTraceRecorder: trace,
        activityEventStore: nil))
    workspaceStore = launchState.workspaceStore
    actionRegistry = try ActionRegistry(descriptors: [])
    actionRegistry = try CommandRoutingLaunchBootstrap.makeForwardedRegistry(for: self, trace: trace)
    bindManagedSSH()
    terminalRuntimeRegistry.bindForwardedPaste(
      client: serviceClient, identity: handshake.cursor.identity, methods: Set(handshake.info.methods),
      isCurrent: { [weak self] pane in
        guard let self, isDisplayed, servicesAvailable else { return false }
        return workspaceStore.workspace(containingPaneContentID: pane)?.tabStore
          .terminalPaneLocation(for: pane) != nil
      })

    terminalMetadata.serverOwnsOrdinaryMetadata = sessionWriter.usesServerTerminalMetadata
    terminalRuntimeRegistry.bindMetadataHandler { [weak self] paneID, signal in
      guard let self, servicesAvailable else { return }
      switch signal {
      case .title: terminalMetadata.handle(signal, for: paneID)
      case .workingDirectory(let report):
        guard !sessionWriter.usesServerTerminalMetadata,
          let path = ownerReportedDirectory(report)
        else { return }
        terminalMetadata.recordAcceptedWorkingDirectory(path, for: paneID)
      default: break
      }
    }
    terminalExitRouter.sessionPersistence = sessionPersistenceCoordinator
    terminalRuntimeRegistry.bindProcessExitHandler { [weak self] paneID, report in
      self?.routeTerminalExit(paneID, report: report, service: service)
    }
    terminalBootstrap.managedSSHRuntime?.handleCleanExit = { [weak self] paneID, resource in
      self?.routeTerminalExit(
        paneID, report: .statusOnly(.exited(code: 0)), service: service, resource: resource)
    }
    if let ghostty = adapter as? GhosttyTerminalRuntimeAdapter {
      ghostty.forwardedReconnectHandler = { _ in onReconnect() }
      ghostty.forwardedShellCWDProvider = { [workspaceStore] paneID in
        workspaceStore.workspace(containingPaneContentID: paneID)?.tabStore
          .terminalPaneLocation(for: paneID)?.effectiveCWD
      }
    }
    if launchState.initialTerminalLaunchMode == .deferRestoredSession,
      let records = AppShellRestorer.restoredWorkspaceRecords(from: plan)
    {
      terminalBootstrap.prepareRestoredLocalTerminals(
        in: records, restoredTerminalPaneIDs: Set(plan.restoredTerminalPaneIDs))
    }
    // Recovered/default panes also need handles, but attach still waits for a visible surface.
    for workspace in workspaceStore.workspaces {
      terminalBootstrap.prepareExistingTerminals(in: workspace.tabStore)
    }
    sessionPersistenceCoordinator.seedServerBaselineIfPreservingStartupRows()
    sessionPersistenceCoordinator.finishStartupPreservation()
    observeTerminalNotifications(replacing: previous)
  }

  var tabStripModel: WorkspaceTabStripModel { projection.model }
  var viewMenuAvailabilityRevision: Int { projection.viewMenuAvailabilityRevision }

  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    isCurrent: @escaping @MainActor () -> Bool, reload: @escaping @MainActor (Error) -> Void
  ) {
    sessionPersistenceCoordinator.observeLayout(
      loaded: loaded, isCurrent: isCurrent,
      applyMetadata: { [weak self] in self?.terminalMetadata.applyServerMetadata($0) }, install: {
      [weak self] rows in
      guard let self else { throw CancellationError() }
      let installed = try AppShellRestorer.installAuthoritativeLayout(
        rows, in: workspaceStore, projection: projection, terminalRegistry: terminalRuntimeRegistry,
        defaultTerminalCWD: handshake.info.home, isGraphActive: isDisplayed,
        savedTerminalDirectories: sessionPersistenceCoordinator.savedTerminalDirectories,
        savedPaneTitles: sessionPersistenceCoordinator.savedPaneTitles,
        savedWorkspaceTabTitles: sessionPersistenceCoordinator.savedWorkspaceTabTitles)
      for pane in installed.removedPanes {
        browserCoordinator.releaseRuntime(for: pane.content.id)
        git?.releaseDiffRuntime(for: pane.content.id)
      }
      for pane in installed.insertedPanes {
        terminalBootstrap.prepareSyncedPane(pane.content, in: pane.tabID)
      }
      observeComposerSelection()
      retryPendingTerminalNotifications()
      panels.profiles.publishPaneProjection(workspaceStore.sshProfilePaneProjection)
      git?.scheduleReconcile()
      files.reconcile()
      tools.reconcile()
    }, reload: reload)
  }

  // The stores are not observable. Reading the projection's copy makes the switcher ask for
  // the rows again after a rename, which changes neither the selection nor the tab strip.
  var switcherModel: WorkspaceSwitcherModel {
    projection.workspaceSwitcherModel ?? workspaceStore.workspaceSwitcherModel()
  }

  func focusSelectedPane(realizeFocus: Bool = true) {
    guard let tab = workspaceStore.selectedTabStore.selectedTab,
      let pane = tab.focusState.selectedPaneContentID
    else { return }
    _ = claimFocus(pane, in: tab.id, realizeFocus: realizeFocus)
  }

  func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    var context = runtimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
    if let tab = context.workspaceTab?.id, composerFocus?.tabID == tab {
      context.composerFocused = true
    } else if let tab = context.workspaceTab?.id, let pane = focus.paneID(in: tab),
      context.selectedPane?.id == pane
    {
      context.keyboardOwnerPane = context.selectedPane
    }
    context = tools.resolve(context)
    return git?.coordinator.actionContextWithRepoContext(context) ?? context
  }

  func liveSSHContext(paneID: PaneContentID, tabID: WorkspaceTabID) -> ResolvedTerminalContextSnapshot? {
    guard isDisplayed, servicesAvailable, workspaceStore.selectedTabStore.selectedTabID == tabID,
      let tab = workspaceStore.selectedTabStore.selectedTab,
      var pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind == .sshTerminal }),
      let resource = pane.sshTerminalContext?.serverResource, resource.owner == handshake.cursor.identity,
      terminalRuntimeRegistry.managedSSHResource(for: paneID) == resource,
      let capability = terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID),
      capability.state == .ready
    else { return nil }
    pane.sshTerminalContext?.remoteConnectionGeneration = capability.generation
    pane.sshTerminalContext?.remoteCapabilityState = capability.state
    pane.sshTerminalContext?.updateRemoteCapabilitySessionID(capability.sessionID)
    pane.sshTerminalContext?.reportedRemoteCWD =
      terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: paneID)?.location
    var providers = TerminalContextProviderStore()
    providers.recordRemoteToolProvider(terminalRuntimeRegistry.remoteToolSnapshot(for: paneID), for: paneID)
    return TerminalContextResolver.resolve(
      pane: pane, workspaceID: workspaceStore.selectedWorkspaceID,
      workspaceTabID: tabID, providers: providers.snapshot(), now: Date())
  }

  var composerService: ServerComposerService {
    ServerComposerService(client: serviceClient, identity: handshake.cursor.identity)
  }

  func sharedComposerComments(for tabID: WorkspaceTabID) -> SharedComposerComments? {
    guard isDisplayed, servicesAvailable, workspaceStore.selectedTabStore.selectedTabID == tabID,
      ["composer.add", "composer.remove"].allSatisfy(handshake.info.methods.contains)
    else { return nil }
    return SharedComposerComments(service: composerService)
  }

  func composerProjection(for tabID: WorkspaceTabID) -> WorkspaceTabComposerProjection? {
    guard isDisplayed, workspaceStore.selectedTabStore.selectedTabID == tabID,
      let projection = self.projection.composerProjection(for: tabID)
    else { return nil }
    return composerCommentObserver?.updatingCommentReadiness(projection) ?? projection
  }

  func tabStoreForGit(_ id: WorkspaceTabID) -> WorkspaceTabStore? {
    runtimeAccess.tabStore(containing: id)
  }

  func refreshGitProjection() { refreshProjection() }

  func dispatch(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
    }
    if sessionPersistenceCoordinator.replaysLayoutAction(request.id) {
      let result = sessionPersistenceCoordinator.dispatchLayoutAction(
        request, context: context ?? actionContext()
      ) { [weak self] request, context in
        guard let self, servicesAvailable else { return .unavailable(Self.offlineAction) }
        return replayLayoutAction(request, context: context, confirmation: confirmation)
      }
      didDispatch(request, result: result)
      return result
    }
    let result = sessionPersistenceCoordinator.withActionMediatedObservationSuppression(
      for: request
    ) {
      if request.id == "pane.close" {
        return withRoutedPaneClose {
          ActionDispatcher(registry: actionRegistry).dispatch(
            request, context: context ?? actionContext(), confirmation: confirmation)
        }
      }
      return ActionDispatcher(registry: actionRegistry).dispatch(
        request, context: context ?? actionContext(), confirmation: confirmation)
    }
    didDispatch(request, result: result)
    return result
  }

  func dispatchAsync(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) async throws -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
    }
    let context = context ?? actionContext()
    let record = sessionPersistenceCoordinator.replaysLayoutAction(request.id)
      ? sessionPersistenceCoordinator.layoutActionRecorder(
        request, context: context, acknowledgedClose: true
      ) { [weak self] request, context in
        guard let self, servicesAvailable else { return .unavailable(Self.offlineAction) }
        return replayLayoutAction(request, context: context, confirmation: confirmation)
      } : nil
    let gitAtDispatch = git
    let result = try await ActionDispatcher(registry: actionRegistry).dispatchAsync(
      request, context: context, confirmation: confirmation
    ) { [self] operation in
      if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
      return sessionPersistenceCoordinator.withActionMediatedObservationSuppression(
        for: request
      ) {
        if request.id == "pane.close" { return withRoutedPaneClose(perform: operation) }
        return operation()
      }
    }
    if (request.id.rawValue.hasPrefix("git.") || request.id.rawValue.hasPrefix("github.")),
      gitAtDispatch !== git
    {
      return .unavailable(Self.gitUnavailable)
    }
    if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
    record?(result)
    didDispatch(request, result: result)
    return result
  }

  private func replayLayoutAction(
    _ request: ActionRequest, context: ActionContextSnapshot, confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    let perform = {
      ActionDispatcher(registry: self.actionRegistry).dispatch(
        request, context: context, confirmation: confirmation)
    }
    let result = request.id == "pane.close" ? withRoutedPaneClose(perform: perform) : perform()
    refreshProjection()
    return result
  }

  private func didDispatch(_ request: ActionRequest, result: ActionDispatchResult) {
    guard !retired, case .succeeded = result else { return }
    sessionPersistenceCoordinator.recordDispatch(request: request, result: result)
    refreshProjection()
    files.reconcile()
    tools.reconcile()
    git?.scheduleReconcile()
    git?.diff.scheduleReconcile()
    if isDisplayed { projection.refreshViewMenuAvailability() }
    switch request.id {
    case "workspace.select", "workspace.next", "workspace.previous", "workspace.create",
      "workspace.delete", "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous",
      "workspace_tab.goto", "workspace_tab.create", "workspace_tab.close":
      if isDisplayed {
        refreshManagedSSHViewers()
        focusSelectedPane()
      }
    default: break
    }
    switch request.id {
    case "pane.close", "workspace_tab.close", "workspace.delete":
      browserCoordinator.reconcileRuntimes()
    default: break
    }
  }

  var isDisplayed = false {
    didSet {
      observeComposerSelection()
      refreshManagedSSHViewers()
      panels.setActive(isDisplayed && servicesAvailable)
      tools.reconcile()
      if isDisplayed {
        guard !oldValue else { return }
        focusSelectedPane(realizeFocus: false)
        if servicesAvailable && Self.supportsGit(handshake) {
          git = ForwardedGitRuntime(graph: self, trace: trace)
          git?.scheduleReconcile()
        }
        files.reconcile()
      } else {
        files.invalidate()
        invalidateGit()
        browser.pendingWebViewFocusRequests.cancelAll()
        browser.addressFocusRegistry.cancelPendingFocus()
        pendingPreviewFocus = nil
        surfaceRegistry.cancelPendingInteractionFocus()
        surfaceRegistry.surface(for: workspaceStore.selectedTabStore.selectedTabID)?.setActive(
          false)
      }
    }
  }

  private static func supportsGit(_ handshake: ServerHandshake) -> Bool {
    ForwardedGitRuntime.requiredMethods.isSubset(of: handshake.info.methods)
  }

  private func invalidateGit() {
    let previous = git
    git = nil
    previous?.invalidate()
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    if id.rawValue.hasPrefix("git.") || id == "workspace_tab.toggle_git_sidebar",
      git == nil || !ownsDisplayedGit()
    {
      return Self.gitUnavailable
    }
    guard servicesAvailable || allowsOfflineNavigation(id) else { return Self.offlineAction }
    if id.rawValue.hasPrefix("composer."), !isDisplayed { return Self.offlineAction }
    let methods = CommandRoutingLaunchBootstrap.forwardedPaneMethods(for: id)
    guard methods.isSubset(of: handshake.info.methods) else {
      return ActionUnavailable(
        reason: "Update Ibudo on the remote server.",
        diagnosticCode: "remote_workspace_update_required")
    }
    return files.actionRefusal(id) ?? panels.actionRefusal(id)
  }

  // These actions select within the retained view and make no host service request.
  func allowsOfflineNavigation(_ id: ActionID) -> Bool {
    guard !retired else { return false }
    if ForwardedWorkspacePanels.sidebarMethods[id] != nil || id == ForwardedFilesRuntime.sidebarAction { return true }
    switch id {
    case "workspace.select", "workspace.next", "workspace.previous",
      "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous", "workspace_tab.goto",
      "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down",
      "pane.focus_in_slot", "workspace_tab.toggle_git_sidebar":
      return true
    default:
      return false
    }
  }

  func claimComposerFocus(in tabID: WorkspaceTabID) {
    guard observesComposerTab(tabID),
      let paneID = workspaceStore.selectedTabStore.selectedTab?
        .focusState.selectedPaneContentID
    else { return }
    focusRevision &+= 1
    composerFocus = (tabID, paneID)
    if pendingPreviewFocus?.tabID == tabID { pendingPreviewFocus = nil }
    let surface = surfaceRegistry.surface(for: tabID)
    surface?.cancelPendingInteractionFocus()
    surface?.setKeyboardFocusedPaneContentID(nil)
  }

  func claimFocus(
    _ paneID: PaneContentID, in tabID: WorkspaceTabID, realizeFocus: Bool = true
  ) -> ActionDispatchResult {
    guard !retired, let store = runtimeAccess.tabStore(containing: tabID),
      let tab = store.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID })
    else { return .unavailable(Self.offlineAction) }

    _ = store.selectPaneContent(paneID, in: tabID)
    let surface = surfaceRegistry.surface(for: tabID)
    if tab.focusState.selectedPaneContentID != paneID,
      let updatedTab = store.tabs.first(where: { $0.id == tabID })
    {
      surface?.installRestoredTab(updatedTab)
    }
    if composerFocus?.tabID == tabID { composerFocus = nil }
    focusRevision &+= 1
    focus.claim(paneID: paneID, tabID: tabID)
    files.reconcile()
    tools.reconcile()
    surface?.setKeyboardFocusedPaneContentID(paneID)
    // A focus request still pending for another pane would take the keyboard back on attach.
    pendingPreviewFocus = nil
    surfaceRegistry.cancelPendingInteractionFocus()
    if !pane.kind.isTerminalLike { terminalRuntimeRegistry.cancelPendingFocus() }
    // An observed click inside a Changes pane keeps its focus for when the view reattaches.
    if pane.kind != .changes || realizeFocus { git?.cancelPendingDiffFocus() }
    if realizeFocus, pane.kind.isTerminalLike {
      if isDisplayed, sessionPersistenceCoordinator.acceptsStructuralActions {
        terminalRuntimeRegistry.focus(paneID)
      } else {
        Self.focusLogger.notice(
          "remote.focus_skipped pane=\(paneID.rawValue.prefix(8), privacy: .public) displayed=\(self.isDisplayed) acceptsLayout=\(self.sessionPersistenceCoordinator.acceptsStructuralActions)")
      }
    }
    if realizeFocus, isDisplayed, pane.kind == .browser, servicesAvailable,
      let store = runtimeAccess.tabStore(containing: tabID)
    {
      browser.focusRuntimeIfNeeded(paneID: paneID, tabID: tabID, store: store)
    }
    if realizeFocus, isDisplayed, pane.kind == .filePreview {
      if let surface {
        _ = surface.realizeInteractionFocus(paneContentID: paneID)
      } else {
        pendingPreviewFocus = (paneID, tabID)
      }
    }
    if realizeFocus, isDisplayed, pane.kind == .changes {
      _ = git?.diff.realizeFocus(for: paneID, intendedWindowID: nil)
    }
    return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
  }

  func paneHasKeyboardFocus(_ paneID: PaneContentID, in tabID: WorkspaceTabID) -> Bool {
    composerFocus?.tabID != tabID && focus.paneID(in: tabID) == paneID
  }

  // The local projection's surface callbacks mutate stores directly. Bind the same surface
  // to this graph's gate so native drag, split and close gestures cannot bypass dispatch.
  func selectedSurface(
    showCloseFailure: (@MainActor (String) async -> Void)? = nil
  ) -> BonsplitWorkspaceTabSurface? {
    // The stores are not observable. Reading the projection makes the view that asks for
    // the surface ask again whenever this graph's tab or workspace selection changes.
    _ = projection.model
    guard !retired else { return nil }
    let store = workspaceStore.selectedTabStore
    guard let tab = store.selectedTab else { return nil }
    if let existing = surfaceRegistry.surface(for: tab.id) {
      existing.setActive(true)
      return existing
    }

    let placeholder: (PaneContentRenderRequest) -> AnyView = { _ in
      AnyView(
        Text(Self.unsupportedAction.reason)
          .font(IbudoTheme.swiftUIFont(size: 12))
          .frame(maxWidth: .infinity, maxHeight: .infinity))
    }
    let renderChanges: (PaneContentRenderRequest) -> AnyView = { [weak self] request in
      guard let self else { return AnyView(EmptyView()) }
      return AnyView(ForwardedPane(
        writer: sessionWriter,
        content: { [weak self] in
          self?.git?.renderChanges(request)
            ?? AnyView(
              Text(Self.gitUnavailable.reason)
                .font(IbudoTheme.swiftUIFont(size: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity))
        },
        reconnect: onReconnect, offlineReason: Self.gitUnavailable.reason))
    }
    let renderBrowser = CommandRoutingLaunchBootstrap.forwardedBrowserMethods.isSubset(
      of: handshake.info.methods) ? browserRenderer() : placeholder
    var renderer = terminalBootstrap.paneContentRenderer(
      renderFilePreview: { [weak self] request in
        self?.files.renderPreview(request) ?? placeholder(request)
      },
      renderBrowser: renderBrowser, renderChanges: renderChanges,
      onObservedFocus: { [weak self] paneID in
        guard let self, let tabID = runtimeAccess.paneOwner(for: paneID)?.workspaceTabID else {
          return
        }
        let result = claimFocus(paneID, in: tabID, realizeFocus: false)
        didDispatch(ActionRequest(id: "pane.focus"), result: result)
      })
    let renderTerminal = renderer.render
    renderer.render = { [weak self] request in
      guard let self else { return AnyView(EmptyView()) }
      guard request.kind.isTerminalLike,
        request.kind != .sshTerminal || terminalBootstrap.managedSSHRuntime != nil
      else { return placeholder(request) }
      return AnyView(
        ForwardedPane(
          writer: sessionWriter, content: { renderTerminal(request) }, reconnect: onReconnect))
    }

    let tabID = tab.id
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: tabID, layoutState: tab.layoutState, paneContents: tab.paneContents,
      reservePane: {
        store.reservePlaceholderPaneIdentity(
          for: tabID, inheritingFrom: $0,
          paneID: SessionPersistenceCoordinator.replayID("new_pane_id").map { PaneContentID($0) },
          slotID: SessionPersistenceCoordinator.replayID("new_slot_id").map { PaneSlotID($0) })
      },
      applySnapshot: { [weak self] snapshot, pane in
        guard let self, sessionPersistenceCoordinator.acceptsStructuralActions else {
          return .rejected(Self.offlineAction.diagnosticCode)
        }
        guard pane == nil || pane?.kind == .terminal || pane?.kind == .browser
          || (pane?.kind == .changes && git != nil)
          || (pane?.kind == .sshTerminal && terminalBootstrap.managedSSHRuntime != nil)
           || (pane?.kind == .filePreview && files.supports(ForwardedFilesRuntime.previewMethods))
        else {
          return .rejected(Self.unsupportedAction.diagnosticCode)
        }
        let result = store.applyBonsplitLayoutSnapshot(
          snapshot, to: tabID, appendingPaneContent: pane)
        if case .applied = result {
          if let pane, pane.kind == .terminal { terminalBootstrap.prepare(pane, in: tabID) }
          retryPendingTerminalNotifications()
          sessionPersistenceCoordinator.recordObservedLayoutMutation(reason: "pane.layout.geometry")
        }
        return result
      },
      focusPaneContent: { [weak self] paneID in
        guard self?.retired == false else { return .notFound(paneID) }
        let result = store.selectPaneContent(paneID, in: tabID)
        if case .focused = result {
          self?.sessionPersistenceCoordinator.recordObservedFocusMutation(reason: "pane.focus")
          self?.files.reconcile()
        }
        return result
      },
      preflightClosePaneContent: { [weak self] paneID in
        guard self?.sessionPersistenceCoordinator.acceptsStructuralActions == true else {
          return .paneNotFound(paneID)
        }
        return store.preflightClosePaneContent(paneID, in: tabID)
      },
      closePaneContent: { [weak self] paneID in
        guard let self, sessionPersistenceCoordinator.acceptsStructuralActions else {
          return .paneNotFound(paneID)
        }
        return closeSurfacePane(paneID, in: tabID, store: store)
      },
      recordDirectCloseMutation: { [weak self] in
        self?.sessionPersistenceCoordinator.recordObservedLayoutMutation(reason: "pane.close")
        self?.files.reconcile()
      },
      dispatchAction: { [weak self] request, confirmation in
        guard let self else { return .unavailable(Self.offlineAction) }
        let result = dispatchSurfaceAction(request, confirmation: confirmation)
        if request.id == "pane.close" {
          CommandRoutingLaunchBootstrap.reportRemoteWorkspaceRefusal(result, target: .forwarded(self)) { message in
            Task { @MainActor [weak self] in
              guard let self else { return }
              let isStillShown: @MainActor () -> Bool = { self.isDisplayed && !self.retired }
              guard isStillShown() else { return }
              let showCloseFailure = showCloseFailure ?? { message in
                await ImagePasteNotificationService.shared.notifyCloseFailure(message: message, isStillShown: isStillShown)
              }
              await showCloseFailure(message)
            }
          }
        }
        return result
      },
      confirmAction: { prompt, _ in RuntimeLaunchBootstrap.confirmAction(prompt) },
      layoutLifecycleRecorder: lifecycle, paneContentRenderer: renderer,
      managedSSHCloseState: store.managedSSHCloseState)
    surfaceRegistry.register(surface, for: tabID)
    surface.setActive(true)
    surface.setKeyboardFocusedPaneContentID(
      composerFocus?.tabID == tabID ? nil : focus.paneID(in: tabID))
    if let pending = pendingPreviewFocus, pending.tabID == tabID {
      pendingPreviewFocus = nil
      _ = surface.realizeInteractionFocus(paneContentID: pending.paneID)
    }
    return surface
  }

  private func withRoutedPaneClose<Result>(perform: () -> Result) -> Result {
    let previous = isRoutedPaneClose
    isRoutedPaneClose = true
    defer { isRoutedPaneClose = previous }
    return perform()
  }

  private func closeSurfacePane(
    _ paneID: PaneContentID, in tabID: WorkspaceTabID, store: WorkspaceTabStore
  ) -> PaneContentCloseResult {
    if isRoutedPaneClose || SessionPersistenceCoordinator.replayingTerminalExit {
      return store.closePaneContent(paneID, in: tabID)
    }
    let preflight = store.preflightClosePaneContent(paneID, in: tabID)
    guard case .closed = preflight else { return preflight }
    if store.tabs.first(where: { $0.id == tabID })?
      .paneContents.first(where: { $0.id == paneID })?.kind == .terminal
    {
      terminalRuntimeRegistry.resetUserClosePreflight(paneID)
      var result = terminalRuntimeRegistry.preflightUserClose(paneID, reason: .userRequested)
      if case .requiresConfirmation(let prompt) = result,
        RuntimeLaunchBootstrap.confirmAction(prompt),
        servicesAvailable
      {
        result = terminalRuntimeRegistry.preflightUserClose(
          paneID, reason: .userConfirmed(prompt.id))
      }
      switch result {
      case .closed, .notRunning:
        let closed = store.closePaneContent(paneID, in: tabID)
        if case .closed = closed {
          _ = terminalRuntimeRegistry.commitUserClose(paneID)
          terminalRuntimeRegistry.destroy(paneID)
        }
        tools.reconcile()
        return closed
      case .requiresConfirmation, .failed: return .paneNotFound(paneID)
      }
    }
    guard terminalBootstrap.managedSSHPaneIDs(in: [paneID]).isEmpty else {
      _ = dispatchSurfaceAction(
        ActionRequest(id: "pane.close", payload: [
          "workspace_tab_id": .string(tabID.rawValue), "pane_id": .string(paneID.rawValue),
        ]), confirmation: .none)
      return .paneNotFound(paneID)
    }
    let result = store.closePaneContent(paneID, in: tabID)
    if case .closed = result { browserCoordinator.releaseRuntime(for: paneID) }
    return result
  }

  func suspend() {
    guard !suspended else { return }
    suspended = true
    observeComposerSelection()
    terminalMetadata.stopObservingNotifications()
    tools.reconcile()
    invalidateGit()
    refreshManagedSSHViewers()
    panels.setActive(false)
    files.invalidate()
    sessionWriter.suspendForwardedWrites()
    // Resolve a pending capture before another graph loads this installation's view state.
    sessionPersistenceCoordinator.flush(reason: "remote_suspended")
  }

  func retire() {
    guard !retired else { return }
    retired = true
    observeComposerSelection()
    terminalMetadata.stopObservingNotifications()
    tools.reconcile()
    invalidateGit()
    refreshManagedSSHViewers()
    browser.pendingWebViewFocusRequests.cancelAll()
    browser.addressFocusRegistry.cancelPendingFocus()
    browser.runtimeStore.reconcile(livePaneContentIDs: [])
    panels.setActive(false)
    files.invalidate()
    sessionWriter.suspendForwardedWrites()
    terminalRuntimeRegistry.bindProcessExitHandler(nil)
    terminalRuntimeRegistry.bindMetadataHandler(nil)
    terminalRuntimeRegistry.bindObservedFocusHandler(nil)
    for pane in workspaceStore.workspaces.flatMap({ $0.tabStore.tabs }).flatMap(\.paneContents)
    where pane.kind == .terminal {
      terminalRuntimeRegistry.destroy(pane.id)
    }
    surfaceRegistry.unregisterMissing(activeTabIDs: [])
  }

  func refreshProjection() {
    observeComposerSelection()
    retryPendingTerminalNotifications()
    projection.refresh()
    panels.profiles.publishPaneProjection(workspaceStore.sshProfilePaneProjection)
  }

  private func routeTerminalExit(
    _ paneID: PaneContentID, report: TerminalProcessExitReport, service: ServerSessionService,
    resource: ServerSSHConnectionResource? = nil
  ) {
    guard !retired, resource != nil || terminalBootstrap.managedSSHPaneIDs(in: [paneID]).isEmpty
    else { return }
    terminalExitRouter.withForwardedExitPolicy(
      for: paneID, report: report, service: service, handshake: handshake
    ) { [weak self] policy in
      guard let self, !retired else { return }
      if let policy, sessionPersistenceCoordinator.acceptsStructuralActions {
        withRoutedPaneClose {
          if let resource {
            terminalExitRouter.handleManagedSSHExit(paneID, resource: resource, policy: policy)
          } else {
            terminalExitRouter.handleExit(paneContentID: paneID, report: report, policy: policy)
          }
        }
      } else {
        terminalRuntimeRegistry.processExited(paneID, report: report, retainingSurface: true)
      }
    }
  }

  private func refreshManagedSSHViewers() {
    guard let managed = terminalBootstrap.managedSSHRuntime else { return }
    let next = isDisplayed && servicesAvailable ? workspaceStore.selectedWorkspaceID : nil
    guard next != managedSSHWorkspaceID else { return }
    managedSSHResumeTask?.cancel()
    managed.cancelPreparations()
    if let old = managedSSHWorkspaceID,
      let store = workspaceStore.workspaceRuntimeOwner(for: old)?.tabStore
    {
      for pane in store.tabs.flatMap(\.paneContents) where pane.kind == .sshTerminal {
        terminalRuntimeRegistry.destroy(pane.id)
      }
    }
    managedSSHWorkspaceID = next
    guard let next else { return }
    managedSSHResumeTask = Task { [weak self] in
      guard !Task.isCancelled, let self, managedSSHWorkspaceID == next, servicesAvailable else {
        return
      }
      terminalBootstrap.prepareRestoredManagedSSH(in: workspaceStore.selectedTabStore)
    }
  }

  private func dispatchSurfaceAction(
    _ request: ActionRequest, confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    guard request.id == "pane.close", case .string(let rawID)? = request.payload["pane_id"],
      !terminalBootstrap.managedSSHPaneIDs(in: [PaneContentID(rawID)]).isEmpty
    else { return dispatch(request, confirmation: confirmation) }
    if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
    let context = actionContext()
    Task { @MainActor [weak self] in
      guard let self else { return }
      let isStillShown: @MainActor () -> Bool = { self.isDisplayed && !self.retired }
      let message: String
      do {
        var result = try await dispatchAsync(request, context: context, confirmation: confirmation)
        if case .requiresConfirmation(let prompt) = result, isDisplayed,
          RuntimeLaunchBootstrap.confirmAction(prompt)
        {
          result = try await dispatchAsync(
            request, context: context, confirmation: .confirmed(prompt.id))
        }
        switch result {
        case .unavailable(let reason): message = reason.reason
        case .failed(let failure): message = failure.message
        default: return
        }
      } catch {
        message = "The close could not be confirmed. Try again."
      }
      guard isStillShown() else { return }
      await ImagePasteNotificationService.shared.notifyCloseFailure(message: message, isStillShown: isStillShown)
    }
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }

  private func browserRenderer() -> (PaneContentRenderRequest) -> AnyView {
    browserCoordinator.paneContentRenderer(
      dispatch: { [weak self] request, windowID in
        guard let self, isDisplayed else { return .unavailable(Self.offlineAction) }
        return dispatch(request, context: actionContext(focusedWindowID: windowID))
      },
      canDispatch: { [weak self] request, windowID in
        guard let self, isDisplayed else { return false }
        return ActionDispatcher(registry: actionRegistry).canDispatch(
          request, context: actionContext(focusedWindowID: windowID))
      },
      attemptPendingFocus: { [weak self] paneID in
        self?.browserCoordinator.attemptPendingWebViewFocus(for: paneID)
      })
  }
}

private struct ForwardedPane: View {
  let writer: ServerSessionPersistence
  let content: () -> AnyView
  let reconnect: () -> Void
  var offlineReason = "Remote server offline."

  var body: some View {
    if writer.acceptsStructuralActions {
      content()
    } else {
      VStack {
        Text(offlineReason)
        Button("Reconnect", action: reconnect)
      }
      .font(IbudoTheme.swiftUIFont(size: 12))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
