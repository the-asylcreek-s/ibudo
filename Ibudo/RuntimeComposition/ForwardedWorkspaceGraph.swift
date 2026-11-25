import AppKit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI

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
  lazy var panels = ForwardedWorkspacePanels(graph: self)
  lazy var files = ForwardedFilesRuntime(graph: self)
  let workspaceStore: WorkspaceStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  let surfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
  let terminalBootstrap: TerminalRuntimeBootstrap
  let sessionWriter: ServerSessionPersistence
  private let browserWebViewFactory: any BrowserWebViewFactory
  private let browserSearchEngine: BrowserSearchEngine
  private let focus = PaneKeyboardFocusState()
  private let trace: RuntimeTraceRecorder
  private let lifecycle: WorkspaceTabTraceRecorder
  private let restoredWindow: RestoredSessionWindow?
  private let terminateDetachedTerminal: @MainActor (PaneContentID) -> Void
  private let onReconnect: @MainActor () -> Void
  private var retired = false
  private var suspended = false
  private var isRoutedPaneClose = false
  private var managedSSHWorkspaceID: WorkspaceID?
  private var managedSSHResumeTask: Task<Void, Never>?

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
    })

  private lazy var runtimeAccess = WorkspaceRuntimeAccess(
    workspaceStore: workspaceStore, bonsplitSurfaceRegistry: surfaceRegistry,
    terminalContextProviders: { TerminalContextProviderStore().snapshot() })

  private lazy var terminalMetadata = TerminalMetadataCoordinator(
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
    onProjectionInvalidated: { [weak self] in self?.projection.refresh() },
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
      self?.projection.refresh()
    },
    focusPane: { [weak self] paneID, tabID in _ = self?.claimFocus(paneID, in: tabID) })

  private lazy var workspaceActions = WorkspacePaneRuntimeCoordinator(
    workspaceStore: workspaceStore, workspaceRuntimeAccess: runtimeAccess,
    terminalRuntimeRegistry: terminalRuntimeRegistry, terminalRuntimeBootstrap: terminalBootstrap,
    terminalExitRouter: terminalExitRouter, bonsplitWorkspaceTabSurfaceRegistry: surfaceRegistry,
    paneKeyboardFocusState: focus,
    workspaceProjectionInvalidationObserver: { [weak self] in self?.projection.refresh() },
    terminateDetachedForwardedTerminal: terminateDetachedTerminal,
    requiresManagedSSHDeletionConfirmation: true)

  private(set) var actionRegistry: ActionRegistry
  private(set) lazy var sessionPersistenceCoordinator = SessionPersistenceCoordinator(
    sessionStore: nil, serverSessionPersistence: sessionWriter,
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
    runtimeTraceRecorder: trace, startsPreservingStartupRows: true)

  init(
    handshake: ServerHandshake, service: ServerSessionService, layout: ServerSessionService.ReadResult,
    viewStateRoot: URL, configuration: ConfigurationBootstrapResult?,
    trace: RuntimeTraceRecorder, adapter: TerminalRuntimeAdapter,
    onWriteFailure: @escaping (Error) -> Void, onOffline: @escaping @MainActor () -> Void,
    onReconnect: @escaping @MainActor () -> Void,
    browserWebViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    paneContentIDGenerator: PaneContentIDGenerator = .uuid(), serverConnection: ServerConnection? = nil
  ) throws {
    serverID = service.serverID
    self.handshake = handshake
    serviceClient = service.client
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
    actionRegistry = try CommandRoutingLaunchBootstrap.makeForwardedRegistry(for: self)
    bindManagedSSH()

    terminalRuntimeRegistry.bindMetadataHandler { [weak self] paneID, signal in
      guard let self, servicesAvailable else { return }
      switch signal {
      case .title: terminalMetadata.handle(signal, for: paneID)
      case .workingDirectory(let report):
        guard let path = ownerReportedDirectory(report) else { return }
        terminalMetadata.recordAcceptedWorkingDirectory(path, for: paneID)
      default: break
      }
    }
    terminalRuntimeRegistry.bindProcessExitHandler { [weak self] paneID, report in
      guard let self, !retired else { return }
      terminalExitRouter.withForwardedExitPolicy(
        for: paneID, report: report, service: service, handshake: handshake
      ) { [weak self] policy in
        guard let self, !retired else { return }
        if let policy, sessionPersistenceCoordinator.acceptsStructuralActions {
          withRoutedPaneClose { terminalExitRouter.handleExit(paneContentID: paneID, report: report, policy: policy) }
        } else {
          terminalRuntimeRegistry.processExited(paneID, report: report, retainingSurface: true)
        }
      }
    }
    if let ghostty = adapter as? GhosttyTerminalRuntimeAdapter {
      ghostty.forwardedTerminalStatusHandler = { _, status in
        if status == .offline { onOffline() }
      }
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
  }

  var tabStripModel: WorkspaceTabStripModel { projection.model }
  var viewMenuAvailabilityRevision: Int { projection.viewMenuAvailabilityRevision }

  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    isCurrent: @escaping @MainActor () -> Bool, reload: @escaping @MainActor (Error) -> Void
  ) {
    sessionPersistenceCoordinator.observeLayout(loaded: loaded, isCurrent: isCurrent, install: {
      [weak self] rows in
      guard let self else { throw CancellationError() }
      let installed = try AppShellRestorer.installAuthoritativeLayout(
        rows, in: workspaceStore, projection: projection, terminalRegistry: terminalRuntimeRegistry,
        defaultTerminalCWD: handshake.info.home, isGraphActive: isDisplayed,
        savedTerminalDirectories: sessionPersistenceCoordinator.savedTerminalDirectories,
        savedPaneTitles: sessionPersistenceCoordinator.savedPaneTitles)
      for pane in installed.insertedPanes {
        terminalBootstrap.prepare(pane.content, in: pane.tabID)
      }
      git?.scheduleReconcile()
      files.reconcile()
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

  private func ownerReportedDirectory(_ report: String) -> String? {
    let host: String?
    let path: String
    let verbatimPrefix = "kitty-shell-cwd://"
    if report.hasPrefix(verbatimPrefix) {
      // This scheme carries the path verbatim; URL parsing would cut it at "#" or "?".
      let rest = report.dropFirst(verbatimPrefix.count)
      guard let slash = rest.firstIndex(of: "/") else { return nil }
      host = String(rest[..<slash])
      path = String(rest[slash...])
    } else {
      guard let uri = URLComponents(string: report), uri.scheme == "file" else { return nil }
      host = uri.host
      path = uri.path
    }
    guard let host = host?.lowercased(),
      host == "localhost" || host == handshake.info.hostname.lowercased(),
      path.hasPrefix("/"), !path.utf8.contains(0)
    else { return nil }
    return path
  }

  func ownerDirectory(for pane: PaneContentRecord) -> (path: String?, source: TerminalContextCWDSource)? {
    guard pane.kind == .terminal, let stored = pane.terminalContext else { return nil }
    let reported = stored.reportedCWD
    let cwd = [reported, stored.requestedCWD, handshake.info.home].compactMap { $0 }
      .first { $0.hasPrefix("/") && !$0.utf8.contains(0) }
    return (cwd, cwd == reported ? .shellReported : .requested)
  }

  func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    var context = runtimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
    if let tab = context.workspaceTab?.id, let pane = focus.paneID(in: tab),
      context.selectedPane?.id == pane
    {
      context.keyboardOwnerPane = context.selectedPane
    }
    let terminalID = context.selectedPane?.kind == .terminal
      ? context.selectedPane?.id : context.lastTerminalLikePane?.id
    if let terminalID, let workspace = context.workspace,
      let tab = workspaceStore.selectedTabStore.selectedTab,
      let pane = tab.paneContents.first(where: { $0.id == terminalID }),
      let directory = ownerDirectory(for: pane)
    {
      let resolved = ResolvedTerminalContextSnapshot(
        workspaceID: workspace.id, workspaceTabID: tab.id, paneContentID: pane.id,
        paneKind: .terminal, resolvedAt: .distantPast, localCWD: directory.path,
        cwdSource: directory.source)
      context.lastTerminalLikePane = TerminalLikeActionContext(
        id: pane.id, sourcePaneTitle: pane.effectiveTitle,
        sourcePaneIndex: pane.displayIndex, localCWD: directory.path,
        resolvedTerminalContext: resolved)
    }
    return git?.coordinator.actionContextWithRepoContext(context) ?? context
  }

  func tabStoreForGit(_ id: WorkspaceTabID) -> WorkspaceTabStore? {
    runtimeAccess.tabStore(containing: id)
  }

  func refreshGitProjection() { projection.refresh() }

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
    if request.id.rawValue.hasPrefix("git."), gitAtDispatch !== git {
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
    projection.refresh()
    return result
  }

  private func didDispatch(_ request: ActionRequest, result: ActionDispatchResult) {
    guard !retired, case .succeeded = result else { return }
    sessionPersistenceCoordinator.recordDispatch(request: request, result: result)
    projection.refresh()
    files.reconcile()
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
      refreshManagedSSHViewers()
      panels.setActive(isDisplayed && servicesAvailable)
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

  func performWorkspaceAction(
    _ request: ActionRequest, context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    let success = ActionDispatchResult.succeeded(ActionDispatchReceipt(actionID: request.id))
    let missing = ActionDispatchResult.unavailable(
      ActionUnavailable(
        reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found"))
    let workspaceID: WorkspaceID? =
      if case .string(let id)? = request.payload["workspace_id"] {
        WorkspaceID(id)
      } else { context.workspace?.id }
    let name: String? = if case .string(let name)? = request.payload["name"] { name } else { nil }
    switch request.id {
    case "workspace.create":
      _ = workspaceActions.createWorkspace(name: name, didActivateSelectedWorkspace: {})
    case "workspace.select":
      guard let workspaceID else { return missing }
      if workspaceStore.selectedWorkspaceID != workspaceID,
        case .notFound = workspaceStore.selectWorkspace(workspaceID)
      {
        return missing
      }
    case "workspace.next", "workspace.previous":
      switch WorkspaceActionHandlers.adjacentWorkspaceID(
        in: workspaceStore, from: workspaceID ?? workspaceStore.selectedWorkspaceID,
        offset: request.id == "workspace.next" ? 1 : -1
      ) {
      case .success(let id): workspaceStore.selectWorkspace(id)
      case .failure(let unavailable): return .unavailable(unavailable)
      }
    case "workspace.rename":
      guard let workspaceID, let name,
        case .renamed = workspaceActions.renameWorkspace(workspaceID, name: name)
      else { return missing }
    case "workspace.delete":
      guard let workspaceID else { return missing }
      switch workspaceActions.deleteWorkspace(
        workspaceID, confirmation: confirmation, removeTerminalContextProviders: { _ in },
        didActivateSelectedWorkspace: {}, didDeleteWorkspace: {}
      ) {
      case .deleted: break
      case .requiresConfirmation(let prompt): return .requiresConfirmation(prompt)
      case .protectedDefault:
        return .unavailable(
          ActionUnavailable(
            reason: "The default workspace cannot be deleted.",
            diagnosticCode: "protected_workspace"))
      default: return missing
      }
    default: return .unavailable(Self.unsupportedAction)
    }
    return success
  }

  func workspaceRequiresAcknowledgedDeletion(_ workspaceID: WorkspaceID) -> Bool {
    !workspaceActions.managedSSHPaneIDs(in: workspaceID).isEmpty
  }

  func performWorkspaceDeletionAcknowledged(
    _ request: ActionRequest, context: ActionContextSnapshot, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let id: WorkspaceID? =
      if case .string(let rawID)? = request.payload["workspace_id"] { WorkspaceID(rawID) }
      else { context.workspace?.id }
    guard let id else {
      return .unavailable(ActionUnavailable(
        reason: "The workspace is no longer available.", diagnosticCode: "workspace_not_found"))
    }
    let result = await workspaceActions.deleteWorkspaceAcknowledged(
      id, confirmation: confirmation, removeTerminalContextProviders: { _ in },
      didActivateSelectedWorkspace: {}, didDeleteWorkspace: {}, canCommit: { servicesAvailable })
    return WorkspaceActionHandlers.deletionDispatchResult(result)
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
    focus.claim(paneID: paneID, tabID: tabID)
    surface?.setKeyboardFocusedPaneContentID(paneID)
    if realizeFocus, isDisplayed, pane.kind.isTerminalLike,
      sessionPersistenceCoordinator.acceptsStructuralActions
    {
      terminalRuntimeRegistry.focus(paneID)
    }
    if realizeFocus, isDisplayed, pane.kind == .browser, servicesAvailable,
      let store = runtimeAccess.tabStore(containing: tabID)
    {
      browser.focusRuntimeIfNeeded(paneID: paneID, tabID: tabID, store: store)
    }
    return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
  }

  func paneHasKeyboardFocus(_ paneID: PaneContentID, in tabID: WorkspaceTabID) -> Bool {
    focus.paneID(in: tabID) == paneID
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
      AnyView(Text(Self.unsupportedAction.reason).frame(maxWidth: .infinity, maxHeight: .infinity))
    }
    let renderChanges: (PaneContentRenderRequest) -> AnyView = { [weak self] request in
      guard let self else { return AnyView(EmptyView()) }
      return AnyView(ForwardedPane(
        writer: sessionWriter,
        content: { [weak self] in
          self?.git?.renderChanges(request)
            ?? AnyView(Text(Self.gitUnavailable.reason).frame(maxWidth: .infinity, maxHeight: .infinity))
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
    surface.setKeyboardFocusedPaneContentID(focus.paneID(in: tabID))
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
    if isRoutedPaneClose { return store.closePaneContent(paneID, in: tabID) }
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

  private func bindManagedSSH() {
    guard CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.isSubset(
      of: handshake.info.methods)
    else { return }
    let service = ServerSSHService(client: serviceClient)
    terminalRuntimeRegistry.bindManagedSSHTools(managedSSHTools(service))
    terminalBootstrap.managedSSHRuntime = ManagedSSHConnectionRuntime(
      service: service, registry: terminalRuntimeRegistry, workspaceStore: { [workspaceStore] in
        workspaceStore
      },
      persist: { [weak self] in
        guard let self, servicesAvailable else { return false }
        return await sessionPersistenceCoordinator.writeNowAndWait(reason: "ssh.connection")
      },
      didUpdate: { [weak self] pane, tabID in
        guard let self, !retired else { return }
        surfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
        if isDisplayed { projection.refresh() }
      },
      didPrepare: { [weak self] paneID in
        guard let self, isDisplayed else { return }
        terminalBootstrap.repairPreparedTerminalHost(paneID)
        if workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID == paneID {
          terminalRuntimeRegistry.focus(paneID)
        }
      }, deliversToolComments: false, supportsClose: handshake.info.methods.contains("ssh.close"))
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
      await managed.waitForCancelledPreparations()
      guard !Task.isCancelled, let self, managedSSHWorkspaceID == next, servicesAvailable else {
        return
      }
      terminalBootstrap.prepareRestoredManagedSSH(in: workspaceStore.selectedTabStore)
    }
  }

  func createManagedSSHPane(
    _ identity: SSHPaneLaunchIdentity, context: ActionContextSnapshot
  ) -> SSHPaneCreationResult {
    if let refusal = actionRefusal("ssh.connect_profile") { return .unavailable(refusal) }
    guard isDisplayed, let tabID = context.workspaceTab?.id,
      let owner = workspaceStore.workspace(containingTabID: tabID),
      owner.workspaceID == workspaceStore.selectedWorkspaceID
    else { return .unavailable(Self.offlineAction) }
    let store = owner.tabStore
    let pane: PaneContentRecord
    if let surface = surfaceRegistry.surface(for: tabID) {
      guard let reserved = store.reserveSSHTerminalPaneContent(
        launchIdentity: identity, in: tabID),
        case .succeeded = surface.performAppendPaneContent(reserved)
      else { return .unavailable(Self.unsupportedAction) }
      pane = reserved
    } else {
      guard case .created(let paneID) = store.createSSHTerminalPane(
        launchIdentity: identity, in: tabID),
        let created = store.tabs.first(where: { $0.id == tabID })?
          .paneContents.first(where: { $0.id == paneID })
      else { return .unavailable(Self.unsupportedAction) }
      pane = created
    }
    terminalBootstrap.prepare(pane, in: tabID)
    _ = claimFocus(pane.id, in: tabID)
    return .succeeded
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
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
