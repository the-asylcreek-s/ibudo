import AppKit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI
import os

/// Owns the workspace, layout stream and pane runtimes for one forwarded installation.
@MainActor
final class ForwardedWorkspaceGraph {
  let layoutChanges = LayoutChangeSignal()
  static let unsupportedAction = ActionUnavailable(
    reason: "Not available in a remote workspace yet",
    diagnosticCode: "remote_workspace_unsupported")
  static let offlineAction = ActionUnavailable(
    reason: "Remote server offline. Reconnect, then try again.",
    diagnosticCode: "remote_workspace_offline")

  static let gitUnavailable = ActionUnavailable(
    reason: "Git is unavailable on this remote server.",
    diagnosticCode: "remote_workspace_git_unavailable")

  var ownsDisplayedGit: @MainActor () -> Bool = { false }
  var floatingPane: @MainActor () -> FloatingPaneController? = { nil }
  var panePopup: @MainActor () -> PanePopupController? = { nil }
  weak var commandPaletteController: CommandPaletteController?
  private(set) var git: ForwardedGitRuntime?

  let id = UUID()
  /// Moves on when the server is lost. `id` outlives a reconnect, so work that must not cross one
  /// compares this instead.
  private(set) lazy var connectionID = id
  var openConfirmations: Set<String> = []
  /// Prompts asked before the server was lost; confirming one later does nothing.
  var expiredConfirmations: Set<String> = []
  let serverID: String
  /// The server's name as the Servers list showed it when this graph connected.
  nonisolated let serverName: String
  let handshake: ServerHandshake
  let fileTreePanelMemory: FileTreePanelMemory
  // A graph that replaces this one takes these over.
  let imagePreviews: GitImagePreviewCache
  let gitPanelMemory: GitPanelMemory
  let serverConnection: ServerConnection?
  let serviceClient: ServerServiceClient
  let relay: LoopbackRelay?
  lazy var managedSSHService = ServerSSHService(client: serviceClient)
  let githubPersistence: GitHubPersistenceAdapter?
  var openGitHubURL: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
  var githubDidChange: @MainActor () -> Void = {}
  var composerDidChange: @MainActor () -> Void = {}
  var notifyComposerFailure: @MainActor (String) -> Void = ComposerActionHandlers.presentSendFailure
  var notifyCommentRemovalFailure: @MainActor (String) -> Void =
    ComposerActionHandlers.presentCommentRemovalFailure
  var composerFocus: (tabID: WorkspaceTabID, paneID: PaneContentID)?
  private let composerRemovalQueue: ComposerCommentRemovalQueue?
  /// Where copy actions and terminal paste read and write; tests pass a private board.
  let pasteboard: NSPasteboard
  private(set) lazy var composerCommentObserver: ComposerCommentObserver? =
    ServerComposerService.methods.isSubset(of: handshake.info.methods)
      ? ComposerCommentObserver(
        service: composerService, workspaceStore: workspaceStore, removalQueue: composerRemovalQueue,
        didChange: { [weak self] in
        self?.refreshProjection()
        self?.composerDidChange()
      }, report: { [weak self] message in self?.notifyCommentRemovalFailure(message) }) : nil
  lazy var panels = ForwardedWorkspacePanels(graph: self)
  lazy var files = ForwardedFilesRuntime(graph: self)
  var toolsDidChange: @MainActor () -> Void = {}
  lazy var tools: ForwardedToolsRuntime = {
    let runtime = ForwardedToolsRuntime(graph: self)
    runtime.onChange = { [weak self] in
      guard let self else { return }
      files.reconcile()
      git?.scheduleReconcile()
      toolsDidChange()
    }
    return runtime
  }()
  let workspaceStore: WorkspaceStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  var prepareUploadPicker: @MainActor (ActionRequest, ActionContextSnapshot) -> (@MainActor () -> Void)? = {
    _, _ in nil
  }
  let surfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
  let terminalBootstrap: TerminalRuntimeBootstrap
  let sessionWriter: ServerSessionPersistence
  let outage = ForwardedOutage()
  private let browserWebViewFactory: any BrowserWebViewFactory
  /// The owner's `terminal.when_last_pane_exits`, kept current by `observeOwnerTerminalPolicy`.
  var ownerLastPaneExit: TerminalLastPaneExitPolicy
  /// The owner's programs, kept current the same way.
  var ownerPrograms: [TerminalProgram] {
    didSet {
      guard ownerPrograms != oldValue, isDisplayed else { return }
      commandPaletteController?.refreshResultsIfOpen(whenShowing: [.program])
    }
  }
  var terminalPolicyObservation: Task<Void, Never>?
  private let launchBrowserSettings: IbudoConfig.Browser
  private let configurationProvider: (() -> ConfigurationBootstrapResult?)?
  /// The viewer's own browser settings, read per use so a config reload applies at once.
  var browserSettings: IbudoConfig.Browser {
    configurationProvider?()?.config.browser ?? launchBrowserSettings
  }
  private let launchFilesSettings: IbudoConfig.Files
  /// The viewer's own file settings, read per use like `browserSettings`.
  var filesSettings: IbudoConfig.Files {
    configurationProvider?()?.config.files ?? launchFilesSettings
  }
  /// The viewer's own step for the Resize Pane keybindings, read per use like `browserSettings`.
  var paneResizeStep: Int {
    configurationProvider?()?.config.terminal.paneResizeStep ?? PaneResizeStep.default
  }
  private let focus = PaneKeyboardFocusState()
  private(set) var focusRevision: UInt64 = 0
  private var focusRevisionAtPaletteOpen: UInt64 = 0
  /// False once an action run from the palette has focused a pane.
  var keepsFocusFromBeforePalette: Bool { focusRevision == focusRevisionAtPaletteOpen }
  let trace: RuntimeTraceRecorder
  private let lifecycle: WorkspaceTabTraceRecorder
  private let restoredWindow: RestoredSessionWindow?
  private let onReconnect: @MainActor () -> Void
  private(set) var retired = false
  private var suspended = false
  /// Shows why a close did not happen; tests replace it because notifications need an app host.
  var showCloseFailure: @MainActor (String, @MainActor () -> Bool) async -> Void = {
    message, isStillShown in
    await ImagePasteNotificationService.shared.notifyCloseFailure(
      message: message, isStillShown: isStillShown)
  }
  static var pasteFailureForTesting: (@MainActor (String) -> Void)?
  private var quitting = false
  private var managedSSHWorkspaceID: WorkspaceID?
  private var managedSSHResumeTask: Task<Void, Never>?
  // A tab whose surface does not exist yet realizes preview focus once the surface is made.
  private var pendingPreviewFocus: (paneID: PaneContentID, tabID: WorkspaceTabID)?
  private static let focusLogger = Logger(subsystem: "com.ibudo.app", category: "TerminalFocus")

  private lazy var sharedURL = BrowserSharedURLWriter(
    sender: { [weak self] in BrowserSharedURLWriter.sender(for: self?.sessionWriter.sessionCommands) },
    ownerURL: { [weak self] url, sshPaneID in self?.ownerURL(url, sshPaneID: sshPaneID) ?? url })

  private(set) lazy var browser = BrowserRuntimeComposition.makeAssembly(
    inputs: .init(
      webViewFactory: browserWebViewFactory, profileDataStoreProvider: .init(),
      searchEngine: { [weak self] in self?.browserSettings.defaultSearchEngine ?? .default },
      addressFocusRegistry: .init(),
      pasteboardCopyResult: pasteboard.textWriter(),
      externalOpenURL: { NSWorkspace.shared.open($0) }, runtimeFocusSuppressionOverride: nil,
      focusRetryScheduler: BrowserFocusDispatchRetryScheduler()),
    trace: trace,
    rewriteLoadURL: { [weak self] url, sshPaneID in
      self?.relayedPageURL(url, sshPaneID: sshPaneID) ?? .failed
    },
    paneSSHPaneID: { [weak self] paneID in
      self.flatMap { BrowserRuntimeComposition.sshPaneID(of: paneID, in: $0.workspaceStore) }
    },
    urlDidCommit: { [weak self] paneID, sshPaneID, url in
      self?.sharedURL.urlDidCommit(paneID, sshPaneID, url)
    }
  ) { [weak self] paneID, context in
    guard let self, servicesAvailable else { return }
    BrowserRuntimeComposition.updateContext(
      paneID: paneID, browserContext: ownerContext(context), workspaceStore: workspaceStore,
      surfaceRegistry: surfaceRegistry, persistence: sessionPersistenceCoordinator)
    pagePorts.pagesChanged()
  }
  private let portScanner: any LocalPortScanning
  private(set) lazy var pagePorts: PagePortForwarder = .init(
    browserStore: browser.runtimeStore, workspaceStore: workspaceStore,
    registry: terminalRuntimeRegistry, scanner: portScanner,
    relay: { [weak self] in self?.relay }, forwardsOwnerPorts: true)

  private(set) lazy var browserCoordinator = BrowserRuntimeCoordinator(
    workspaceStore: workspaceStore, bonsplitWorkspaceTabSurfaceRegistry: surfaceRegistry,
    browserRuntimeStore: browser.runtimeStore,
    pendingWebViewFocusRequests: browser.pendingWebViewFocusRequests,
    addressFocusRegistry: browser.addressFocusRegistry,
    canRecordRuntimeFailure: { [weak self] in self?.servicesAvailable == true })

  var servicesAvailable: Bool {
    // Read first: it is the observable part, so a view shown offline redraws on the return.
    sessionPersistenceCoordinator.acceptsStructuralActions && !retired && !suspended
  }

  /// For display only: what this server can do, whether or not it is reachable now.
  func offers(_ methods: Set<String>) -> Bool { methods.isSubset(of: handshake.info.methods) }

  lazy var projection = WorkspaceTabActionContextProjection(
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
    paneOwnerProvider: { [workspaceStore] in
      workspaceStore.workspace(containingPaneContentID: $0)
    },
    selectedWorkspaceTabStoreProvider: { [workspaceStore] in workspaceStore.selectedTabStore },
    onSessionMetadataChanged: { [weak self] in
      guard let self, servicesAvailable else { return }
      sessionPersistenceCoordinator.markViewStateDirty()
    },
    onProjectionInvalidated: { [weak self] in self?.refreshProjection() },
    onTerminalWorkingDirectoryReported: { [weak self] _, _ in
      guard let self else { return }
      git?.scheduleReconcile()
      files.reconcile()
    },
    syncVisiblePaneContent: { [surfaceRegistry] tab, pane in
      surfaceRegistry.surface(for: tab)?.updatePaneContent(pane)
    })

  private let sessionPersistenceScheduler: SessionPersistenceScheduling
  private(set) var actionRegistry: ActionRegistry
  private(set) lazy var sessionPersistenceCoordinator = SessionPersistenceCoordinator(
    serverSessionPersistence: sessionWriter,
    writeSnapshotProvider: { [workspaceStore] in
      SessionPersistenceWriteSnapshot(workspaceStore: workspaceStore)
    },
    actionRegistry: actionRegistry,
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
    scheduler: sessionPersistenceScheduler,
    runtimeTraceRecorder: trace)

  init(
    handshake: ServerHandshake, service: ServerSessionService, layout: ServerSessionService.ReadResult,
    viewStateRoot: URL, configuration: ConfigurationBootstrapResult?,
    trace: RuntimeTraceRecorder, adapter: TerminalRuntimeAdapter,
    onWriteFailure: @escaping (Error) -> Void,
    onReconnect: @escaping @MainActor () -> Void,
    browserWebViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    paneContentIDGenerator: PaneContentIDGenerator = .uuid(), serverConnection: ServerConnection? = nil,
    clientDatabase: AppDatabase? = nil, composerRemovalQueue: ComposerCommentRemovalQueue? = nil,
    relay: LoopbackRelay? = nil, portScanner: (any LocalPortScanning)? = nil,
    replacing previous: ForwardedWorkspaceGraph? = nil,
    sessionPersistenceScheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
    configurationProvider: (() -> ConfigurationBootstrapResult?)? = nil,
    pasteboard: NSPasteboard = .general, serverName: String? = nil
  ) throws {
    self.pasteboard = pasteboard
    imagePreviews = previous?.imagePreviews ?? GitImagePreviewCache()
    gitPanelMemory = previous?.gitPanelMemory ?? GitPanelMemory()
    fileTreePanelMemory = previous?.fileTreePanelMemory ?? FileTreePanelMemory()
    self.serverName = serverName ?? handshake.info.hostname
    self.composerRemovalQueue = composerRemovalQueue
    self.sessionPersistenceScheduler = sessionPersistenceScheduler
    serverID = service.serverID
    self.handshake = handshake
    self.serverConnection = serverConnection
    serviceClient = service.client
    self.portScanner = portScanner ?? ServerPortScanner(client: service.client)
    if let relay {
      self.relay = relay
    } else if case .forwarded(let forwarded)? = serverConnection {
      self.relay = LoopbackRelay { try await forwarded.openRelay($0) }
    } else {
      self.relay = nil
    }
    githubPersistence = clientDatabase.map {
      GitHubRuntimePersistenceComposition.make(
        configuration, $0, installationID: handshake.cursor.identity.serverID,
        usesLegacyJournal: false)
    }
    let home = handshake.info.home
    self.trace = trace
    self.onReconnect = onReconnect
    self.browserWebViewFactory = browserWebViewFactory
    launchBrowserSettings = (configuration?.config ?? .defaults).browser
    launchFilesSettings = (configuration?.config ?? .defaults).files
    ownerLastPaneExit = handshake.info.whenLastPaneExits ?? .default
    ownerPrograms = handshake.info.programs ?? []
    self.configurationProvider = configurationProvider
    lifecycle = WorkspaceTabTraceRecorder(runtimeTraceRecorder: trace)
    terminalRuntimeRegistry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    terminalBootstrap = TerminalRuntimeBootstrap(
      registry: terminalRuntimeRegistry, defaultTerminalCWD: home,
      runtimeTraceRecorder: trace, configuration: configuration,
      configResolver: TerminalConfigRuntimeBridge().resolve, isForwarded: true)
    terminalBootstrap.configurationProvider = configurationProvider
    let viewState = SessionViewStateStore(root: viewStateRoot, serverID: service.serverID)
    sessionWriter = ServerSessionPersistence(
      service: service, revision: layout.sessionRevision,
      owner: .forwarded(onWriteFailure: onWriteFailure), viewState: viewState,
      committedRows: layout.snapshot.storageRows)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: home, usesReportedCWDForRelaunch: false)
      .plan(from: viewState.load(layout.snapshot.storageRows))
    restoredWindow = plan.window
    let launchState = AppShellRestorer.makeWorkspaceStoreLaunchState(
      RuntimeLaunchWorkspaceStoreInputs(
        restorePlan: plan, workspaceIDGenerator: .uuid(), workspaceTabIDGenerator: .uuid(),
        paneContentIDGenerator: paneContentIDGenerator, defaultTerminalCWD: home,
        workspaceTabLifecycleRecorder: lifecycle, runtimeTraceRecorder: trace,
        activityEventStore: nil))
    workspaceStore = launchState.workspaceStore
    surfaceRegistry.workspaceStore = { [workspaceStore] in workspaceStore }
    terminalBootstrap.workspaceIDProvider = { [workspaceStore] tabID in
      workspaceStore.workspace(containingTabID: tabID)?.workspaceID
    }
    actionRegistry = try ActionRegistry(descriptors: [])
    actionRegistry = try CommandRoutingLaunchBootstrap.makeForwardedRegistry(for: self, trace: trace)
    bindManagedSSH()
    observeOwnerTerminalPolicy()
    bindForwardedPasteLoading()
    terminalRuntimeRegistry.bindForwardedPaste(
      client: serviceClient, identity: handshake.cursor.identity, methods: Set(handshake.info.methods),
      // Only a pane on screen can be pasted into: a displayed graph's, a popup's or the floating
      // one.
      isDisplayed: { [weak self] in
        self?.isDisplayed == true || self?.terminalRuntimeRegistry.popup.paneIDs.isEmpty == false
          || self?.terminalRuntimeRegistry.floatingPaneID != nil
      },
      isCurrent: { [weak self] pane in
        guard let self, servicesAvailable,
          let tabStore = workspaceStore.workspace(containingPaneContentID: pane)?.tabStore
        else { return false }
        // Managed SSH panes paste through the owner's SSH session, so they count too.
        return tabStore.terminalPaneLocation(for: pane) != nil
          || tabStore.tabs.contains { $0.paneContents.contains { $0.id == pane && $0.kind == .sshTerminal } }
      },
      endsSilently: { [weak self, workspaceStore] pane in
        // A removed server's graph can be gone by now, and its paste still reports.
        self?.quitting == true || workspaceStore.workspace(containingPaneContentID: pane) == nil
      },
      onHiddenFailure: { message in
        if let report = Self.pasteFailureForTesting { return report(message) }
        guard !LocalTerminalServer.isRunningUnderXCTest else { return }
        Task { await ImagePasteNotificationService.shared.notifyPasteFailure(message: message) }
      },
      connection: { [weak self] in self?.connectionID })

    bindTerminalLinkOpening()
    TerminalRuntimeBootstrap.bindProcessExit(registry: terminalRuntimeRegistry, bootstrap: terminalBootstrap)
    // A finished command may have run `git init`; nothing else here reads terminal metadata.
    terminalRuntimeRegistry.bindMetadataHandler { [weak self] paneID, signal in
      guard case .commandFinished = signal else { return }
      self?.git?.commandFinished(in: paneID)
    }
    if let ghostty = adapter as? GhosttyTerminalRuntimeAdapter {
      ghostty.forwardedReconnectHandler = { _ in onReconnect() }
      ghostty.offlineScreensHandler = { [outage] in outage.setOfflineTerminals($0) }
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
    observeTerminalNotifications(replacing: previous)
  }

  var tabStripModel: WorkspaceTabStripModel { projection.model }
  var viewMenuAvailabilityRevision: Int { projection.viewMenuAvailabilityRevision }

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
    pane.sshTerminalContext?.fallbackRemoteCWD =
      terminalRuntimeRegistry.sshRemoteFallbackCWD(for: paneID)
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
      var projection = self.projection.composerProjection(for: tabID)
    else { return nil }
    projection.serverOffline = !servicesAvailable
    return composerCommentObserver?.updatingCommentReadiness(projection) ?? projection
  }

  func tabStoreForGit(_ id: WorkspaceTabID) -> WorkspaceTabStore? {
    runtimeAccess.tabStore(containing: id)
  }

  func refreshGitProjection() { refreshProjection() }

  /// Replaces this graph's session stream as the way Diff panes open, for component tests.
  var diffPaneOpenerOverride: DiffPaneOpener?

  var isDisplayed = false {
    didSet {
      observeComposerSelection()
      refreshManagedSSHViewers()
      panels.setActive(isDisplayed && servicesAvailable)
      tools.reconcile()
      if isDisplayed {
        guard !oldValue else { return }
        focusSelectedPane(realizeFocus: false)
        resumeGitAndFiles()
      } else {
        files.pause()
        git?.pause()
        cancelPendingPaneFocus()
        surfaceRegistry.surface(for: workspaceStore.selectedTabStore.selectedTabID)?.setActive(
          false)
      }
    }
  }

  private func resumeGitAndFiles() {
    if let git {
      git.resume()
    } else if servicesAvailable && Self.supportsGit(handshake) {
      git = ForwardedGitRuntime(graph: self, trace: trace)
      git?.scheduleReconcile()
    }
    files.resume()
  }

  private static func supportsGit(_ handshake: ServerHandshake) -> Bool {
    ForwardedGitRuntime.requiredMethods.isSubset(of: handshake.info.methods)
  }

  private func invalidateGit() {
    let previous = git
    git = nil
    previous?.invalidate()
  }

  func claimComposerFocus(in tabID: WorkspaceTabID) {
    // Typing in the composer stays on this Mac, so it needs no server.
    guard isDisplayed, workspaceStore.selectedTabStore.selectedTabID == tabID,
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

  private func cancelPendingPaneFocus() {
    browser.pendingWebViewFocusRequests.cancelAll()
    browser.addressFocusRegistry.cancelPendingFocus()
    terminalRuntimeRegistry.cancelPendingFocus()
    git?.cancelPendingDiffFocus()
    pendingPreviewFocus = nil
    surfaceRegistry.cancelPendingInteractionFocus()
  }

  /// The palette is about to open and takes the keyboard. A pane still marked as having it, or
  /// waiting for it, would take it back when its view attaches. Closing the palette focuses the
  /// selected pane again, or the panel it was opened from.
  func yieldKeyboardToPalette() {
    focusRevisionAtPaletteOpen = focusRevision
    cancelPendingPaneFocus()
    surfaceRegistry.surface(for: workspaceStore.selectedTabStore.selectedTabID)?
      .setKeyboardFocusedPaneContentID(nil)
  }

  func claimFocus(
    _ paneID: PaneContentID, in tabID: WorkspaceTabID, realizeFocus: Bool = true
  ) -> ActionDispatchResult {
    guard !retired, let store = runtimeAccess.tabStore(containing: tabID),
      let tab = store.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID })
    else { return .unavailable(Self.offlineAction) }

    _ = store.selectPaneContent(paneID, in: tabID)
    sessionPersistenceCoordinator.markViewStateDirty()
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
    git?.scheduleReconcile()
    let paletteOpen = AppShellRouteContextProvider.isCommandPaletteOpen()
    let realizeFocus = realizeFocus && !paletteOpen
    surface?.setKeyboardFocusedPaneContentID(paletteOpen ? nil : paneID)
    // A focus request still pending for another pane would take the keyboard back on attach.
    pendingPreviewFocus = nil
    surfaceRegistry.cancelPendingInteractionFocus()
    if !pane.kind.isTerminalLike { terminalRuntimeRegistry.cancelPendingFocus() }
    // An observed click inside a Changes pane keeps its focus for when the view reattaches.
    if pane.kind != .diff || realizeFocus { git?.cancelPendingDiffFocus() }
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
    if realizeFocus, isDisplayed, pane.kind == .diff {
      _ = git?.diff.realizeFocus(for: paneID, intendedWindowID: nil)
    }
    return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
  }

  func paneHasKeyboardFocus(_ paneID: PaneContentID, in tabID: WorkspaceTabID) -> Bool {
    composerFocus?.tabID != tabID && focus.paneID(in: tabID) == paneID
  }

  // The local projection's surface callbacks mutate stores directly. Bind the same surface
  // to this graph's gate so native drag, split and close gestures cannot bypass dispatch.
  func selectedSurface() -> BonsplitWorkspaceTabSurface? {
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
    let renderDiff: (PaneContentRenderRequest) -> AnyView = { [weak self] request in
      guard let self else { return AnyView(EmptyView()) }
      return forwardedPane(request) { [weak self] in
        self?.git?.renderDiff(request)
          ?? AnyView(
            Text(Self.gitUnavailable.reason)
              .font(IbudoTheme.swiftUIFont(size: 12))
              .frame(maxWidth: .infinity, maxHeight: .infinity))
      }
    }
    let browser =
      offers(CommandRoutingLaunchBootstrap.forwardedBrowserMethods) ? browserRenderer() : placeholder
    let renderBrowser: (PaneContentRenderRequest) -> AnyView = { [weak self] request in
      self?.forwardedPane(request) { browser(request) } ?? AnyView(EmptyView())
    }
    var renderer = terminalBootstrap.paneContentRenderer(
      renderFilePreview: { [weak self] request in
        self?.forwardedPane(request) { [weak self] in
          self?.files.renderPreview(request) ?? placeholder(request)
        } ?? AnyView(EmptyView())
      },
      renderBrowser: renderBrowser, renderDiff: renderDiff,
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
      return forwardedPane(request) { renderTerminal(request) }
    }

    let tabID = tab.id
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: tabID, layoutState: tab.layoutState, paneContents: tab.paneContents,
      applySnapshot: { [weak self] snapshot in
        guard let self, sessionPersistenceCoordinator.acceptsStructuralActions else {
          return .rejected(Self.offlineAction.diagnosticCode)
        }
        let result = store.applyBonsplitLayoutSnapshot(snapshot, to: tabID)
        if case .applied = result {
          retryPendingTerminalNotifications()
          sessionPersistenceCoordinator.markViewStateDirty()
        }
        return result
      },
      focusPaneContent: { [weak self] paneID in
        guard self?.retired == false else { return .notFound(paneID) }
        let result = store.selectPaneContent(paneID, in: tabID)
        if case .focused = result {
          self?.sessionPersistenceCoordinator.markViewStateDirty()
          self?.files.reconcile()
        }
        return result
      },
      dispatchAction: { [weak self] request, confirmation in
        guard let self else { return .unavailable(Self.offlineAction) }
        return dispatchSurfaceAction(request, confirmation: confirmation)
      },
      confirmAction: { prompt, _ in RuntimeLaunchBootstrap.confirmAction(prompt) },
      layoutLifecycleRecorder: lifecycle, paneContentRenderer: renderer,
      managedSSHCloseState: store.managedSSHCloseState)
    surface.paneOwnerServerID = { [serverID] in serverID }
    surface.openInPopup = { [weak self] in self?.panePopup()?.open($0) }
    surface.setDividerRatio = { [weak self] branch, ratio in
      let arrangement = PaneArrangement(
        commands: { self?.sessionWriter.sessionCommands },
        focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } })
      return await arrangement.setRatio(tab: tabID, branch: branch, ratio: ratio)
    }
    surface.currentTabRecord = { [store] in store.tabs.first { $0.id == tabID } }
    surfaceRegistry.register(surface, for: tabID)
    restoreForwardedPasteLoading(in: tab, surface: surface)
    surface.setActive(true)
    surface.setKeyboardFocusedPaneContentID(
      composerFocus?.tabID == tabID || AppShellRouteContextProvider.isCommandPaletteOpen()
        ? nil : focus.paneID(in: tabID))
    if let pending = pendingPreviewFocus, pending.tabID == tabID {
      pendingPreviewFocus = nil
      _ = surface.realizeInteractionFocus(paneContentID: pending.paneID)
    }
    return surface
  }

  func suspend() {
    guard !suspended else { return }
    sessionWriter.viewState?.flush()
    suspended = true
    connectionID = UUID()
    expiredConfirmations.formUnion(openConfirmations)
    openConfirmations = []
    observeComposerSelection()
    terminalMetadata.stopObservingNotifications()
    terminalMetadata.releasePaneStatus()
    tools.reconcile()
    git?.disconnect()
    refreshManagedSSHViewers()
    panels.setActive(false)
    files.pause()
    sessionWriter.suspendForwardedObservation()
    outage.setServerOffline(true)
  }

  /// Takes up a suspended graph again, once its endpoint reaches the same server run.
  func resume(_ layout: ServerSessionService.ReadResult) throws {
    guard suspended, !retired else { return }
    try sessionWriter.resumeForwardedObservation(
      layout, coordinator: sessionPersistenceCoordinator, install: installRows)
    suspended = false
    outage.setServerOffline(false)
    refreshProjection()
    observeTerminalNotifications(replacing: nil)
    panels.setActive(isDisplayed)
    tools.reconcile()
    refreshManagedSSHViewers()
    terminalRuntimeRegistry.reconnectForwardedTerminals()
    guard isDisplayed else { return }
    resumeGitAndFiles()
  }

  func finishSavingForAppTermination() async {
    quitting = true
    await git?.commitDiffRestoreHints()
    await sessionPersistenceCoordinator.finishSavingForAppTermination()
  }

  func retire() {
    guard !retired else { return }
    retired = true
    sessionWriter.hidesContent = true
    terminalPolicyObservation?.cancel()
    terminalPolicyObservation = nil
    sessionWriter.viewState?.retire()
    observeComposerSelection()
    terminalMetadata.stopObservingNotifications()
    terminalMetadata.releasePaneStatus()
    tools.reconcile()
    invalidateGit()
    refreshManagedSSHViewers()
    terminalBootstrap.managedSSHRuntime?.cancelPreparations()
    browser.pendingWebViewFocusRequests.cancelAll()
    browser.addressFocusRegistry.cancelPendingFocus()
    browser.runtimeStore.reconcile(livePaneContentIDs: [])
    panels.setActive(false)
    files.invalidate()
    sessionWriter.suspendForwardedObservation()
    terminalRuntimeRegistry.bindProcessExitHandler(nil)
    terminalRuntimeRegistry.bindObservedFocusHandler(nil)
    terminalRuntimeRegistry.bindOpenPathHandler(nil)
    terminalRuntimeRegistry.bindOpenURLRewriteHandler(nil)
    relay?.close()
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

  func refreshManagedSSHViewers() {
    guard let managed = terminalBootstrap.managedSSHRuntime else { return }
    let next = isDisplayed && servicesAvailable ? workspaceStore.selectedWorkspaceID : nil
    // Ahead of the guard: an already hidden graph can still hold a viewer for a paste.
    if next == nil { releaseHiddenSSHViewers() }
    guard next != managedSSHWorkspaceID else { return }
    managedSSHResumeTask?.cancel()
    // A workspace switch keeps earlier viewers: their hosts hide and release like terminal panes.
    // Only a graph that stops being active drops them and the observation.
    managedSSHWorkspaceID = next
    guard let next else { return }
    managedSSHResumeTask = Task { [weak self] in
      guard !Task.isCancelled, let self, managedSSHWorkspaceID == next, servicesAvailable else {
        return
      }
      terminalBootstrap.prepareRestoredManagedSSH(in: workspaceStore.selectedTabStore)
      // A pane in its own window may be in another workspace.
      for pane in workspaceStore.workspaces.flatMap(\.tabStore.tabs).flatMap(\.paneContents)
      where terminalRuntimeRegistry.hasOwnWindow(pane.id) {
        managed.prepare(pane)
      }
    }
  }

  /// Whether the pane can be on screen: its graph is, or it has its own window.
  func views(_ paneID: PaneContentID) -> Bool {
    isDisplayed || terminalRuntimeRegistry.hasOwnWindow(paneID)
  }

  /// A viewer with a paste still running stays until it ends, while the server is reachable. The
  /// owner's connections stay observed that long, so a dropped one still ends the paste. The
  /// viewer of a pane in its own window stays, and keeps its screen through a drop.
  func releaseHiddenSSHViewers() {
    // A shown graph keeps its viewers, and so their screens, through a drop.
    let keepsViewers = isDisplayed && suspended && !retired && !sessionWriter.hidesContent
    var pasting = false
    var ownWindowPanes: [PaneContentRecord] = []
    for pane in workspaceStore.workspaces.flatMap({ $0.tabStore.tabs }).flatMap(\.paneContents)
    where pane.kind == .sshTerminal {
      let hasOwnWindow =
        !retired && !sessionWriter.hidesContent && terminalRuntimeRegistry.hasOwnWindow(pane.id)
      if hasOwnWindow { ownWindowPanes.append(pane) }
      guard terminalRuntimeRegistry.hasLiveEntry(pane.id) else { continue }
      if keepsViewers || (hasOwnWindow && !servicesAvailable) {
        // The paste must not arrive after the reconnect.
        terminalRuntimeRegistry.cancelImagePaste(for: pane.id)
      } else if servicesAvailable && terminalRuntimeRegistry.isImagePasteLoading(for: pane.id) {
        pasting = true
      } else if !hasOwnWindow {
        terminalRuntimeRegistry.destroy(pane.id)
      }
    }
    if !pasting {
      terminalBootstrap.managedSSHRuntime?.cancelPreparations()
      for pane in ownWindowPanes { terminalBootstrap.managedSSHRuntime?.prepare(pane) }
    }
  }

  private func forwardedPane(
    _ request: PaneContentRenderRequest, content: @escaping () -> AnyView
  ) -> AnyView {
    forwardedPane(
      request.paneContentID,
      isInFocusedSplit: { [weak surfaceRegistry] in
        surfaceRegistry?.surface(for: request.workspaceTabID)?.focusedPaneContentID
          == request.paneContentID
      }, content: content)
  }

  func forwardedPane(
    _ paneID: PaneContentID, isInFocusedSplit: @escaping () -> Bool = { true },
    content: @escaping () -> AnyView
  ) -> AnyView {
    AnyView(
      ForwardedPane(
        paneID: paneID, writer: sessionWriter, outage: outage,
        isInFocusedSplit: isInFocusedSplit, content: content, reconnect: onReconnect))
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
  let paneID: PaneContentID
  let writer: ServerSessionPersistence
  let outage: ForwardedOutage
  let isInFocusedSplit: () -> Bool
  let content: () -> AnyView
  let reconnect: () -> Void

  /// A split without focus is already faint, so it loses less: offline panes look alike.
  private var opacity: Double {
    guard outage.covers(paneID) else { return 1 }
    let unfocused = 1 - PaneTabsPreference.shared.unfocusedDimming
    return min(0.4, unfocused) / (isInFocusedSplit() ? 1 : unfocused)
  }

  var body: some View {
    if !writer.hidesContent {
      // The content keeps its place in the view tree through a drop, and so keeps its state.
      content()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .chromeOpacity(opacity)
    } else {
      VStack {
        Text("Remote server offline.")
        Button(action: reconnect) { Text("Reconnect").font(IbudoTheme.swiftUIFont(size: 12)) }
      }
      .font(IbudoTheme.swiftUIFont(size: 12))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
