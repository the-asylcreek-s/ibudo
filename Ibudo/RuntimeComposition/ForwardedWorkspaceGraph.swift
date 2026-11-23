import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI

/// Assembly for a terminal-only installation. The local runtime is not a dependency.
@MainActor
final class ForwardedWorkspaceGraph {
  static let unsupportedAction = ActionUnavailable(
    reason: "Not available in a remote workspace yet",
    diagnosticCode: "remote_workspace_unsupported")
  static let offlineAction = ActionUnavailable(
    reason: "Remote server offline. Reconnect to change its layout.",
    diagnosticCode: "remote_workspace_offline")

  let id = UUID()
  let serverID: String
  let handshake: ServerHandshake
  let serviceClient: ServerServiceClient
  lazy var panels = ForwardedWorkspacePanels(graph: self)
  let workspaceStore: WorkspaceStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  let surfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
  let terminalBootstrap: TerminalRuntimeBootstrap
  let sessionWriter: ServerSessionPersistence
  private let focus = PaneKeyboardFocusState()
  private let trace: RuntimeTraceRecorder
  private let lifecycle: WorkspaceTabTraceRecorder
  private let lastPaneExitPolicy: TerminalLastPaneExitPolicy
  private let restoredWindow: RestoredSessionWindow?
  private let terminateDetachedTerminal: @MainActor (PaneContentID) -> Void
  private let onReconnect: @MainActor () -> Void
  private var retired = false
  private var suspended = false
  private var isRoutedPaneClose = false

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
    paneOwnerProvider: { [workspaceStore] in
      workspaceStore.workspace(containingPaneContentID: $0)
    },
    selectedWorkspaceTabStoreProvider: { [workspaceStore] in workspaceStore.selectedTabStore },
    onSessionMetadataChanged: { [weak self] in
      guard let self, !retired, sessionPersistenceCoordinator.acceptsStructuralActions else {
        return
      }
      sessionPersistenceCoordinator.scheduleDebouncedWrite(reason: "terminal.title")
    },
    onProjectionInvalidated: { [weak self] in self?.projection.refresh() },
    syncVisiblePaneContent: { [surfaceRegistry] tab, pane in
      surfaceRegistry.surface(for: tab)?.updatePaneContent(pane)
    })

  private lazy var terminalExitRouter = TerminalExitRouter(
    store: workspaceStore.selectedTabStore, registry: terminalRuntimeRegistry,
    bootstrap: terminalBootstrap, bonsplitSurfaceRegistry: surfaceRegistry,
    lastPaneExitPolicy: lastPaneExitPolicy, runtimeTraceRecorder: trace,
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
    terminateDetachedForwardedTerminal: terminateDetachedTerminal)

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
    onReconnect: @escaping @MainActor () -> Void
  ) throws {
    serverID = service.serverID
    self.handshake = handshake
    serviceClient = service.client
    let home = handshake.info.home
    self.trace = trace
    self.onReconnect = onReconnect
    lastPaneExitPolicy = configuration?.config.terminal.whenLastPaneExits ?? .default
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
    let plan = try SessionRestorePlanner(defaultTerminalCWD: home).plan(
      from: viewState.load(layout.snapshot.storageRows), restoreOnStartup: .lastSession)
    restoredWindow = plan.window
    let launchState = AppShellRestorer.makeWorkspaceStoreLaunchState(
      RuntimeLaunchWorkspaceStoreInputs(
        restorePlan: plan, workspaceIDGenerator: .uuid(), workspaceTabIDGenerator: .uuid(),
        paneContentIDGenerator: .uuid(), defaultTerminalCWD: home,
        workspaceTabLifecycleRecorder: lifecycle, runtimeTraceRecorder: trace,
        activityEventStore: nil))
    workspaceStore = launchState.workspaceStore
    actionRegistry = try ActionRegistry(descriptors: [])
    actionRegistry = try CommandRoutingLaunchBootstrap.makeForwardedRegistry(for: self)

    terminalRuntimeRegistry.bindMetadataHandler { [weak self] paneID, signal in
      guard let self, !retired, sessionPersistenceCoordinator.acceptsStructuralActions,
        case .title = signal
      else { return }
      terminalMetadata.handle(signal, for: paneID)
    }
    terminalRuntimeRegistry.bindProcessExitHandler { [weak self] paneID, report in
      guard let self, !retired else { return }
      if sessionPersistenceCoordinator.acceptsStructuralActions {
        withRoutedPaneClose {
          terminalExitRouter.handleExit(paneContentID: paneID, report: report)
        }
      } else {
        terminalRuntimeRegistry.processExited(paneID, report: report, retainingSurface: true)
      }
    }
    if let ghostty = adapter as? GhosttyTerminalRuntimeAdapter {
      ghostty.forwardedTerminalStatusHandler = { _, status in
        if status == .offline { onOffline() }
      }
      ghostty.forwardedReconnectHandler = { _ in onReconnect() }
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

  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    isCurrent: @escaping @MainActor () -> Bool, reload: @escaping @MainActor (Error) -> Void
  ) {
    sessionPersistenceCoordinator.observeLayout(loaded: loaded, isCurrent: isCurrent, install: {
      [weak self] rows in
      guard let self else { throw CancellationError() }
      let installed = try AppShellRestorer.installAuthoritativeLayout(
        rows, in: workspaceStore, projection: projection, terminalRegistry: terminalRuntimeRegistry,
        defaultTerminalCWD: handshake.info.home, isGraphActive: isDisplayed)
      for pane in installed.insertedPanes {
        terminalBootstrap.prepare(pane.content, in: pane.tabID)
      }
    }, reload: reload)
  }

  // The stores are not observable. Reading the projection's copy makes the switcher ask for
  // the rows again after a rename, which changes neither the selection nor the tab strip.
  var switcherModel: WorkspaceSwitcherModel {
    projection.workspaceSwitcherModel ?? workspaceStore.workspaceSwitcherModel()
  }

  func focusSelectedPane() {
    guard let tab = workspaceStore.selectedTabStore.selectedTab,
      let pane = tab.focusState.selectedPaneContentID
    else { return }
    _ = claimFocus(pane, in: tab.id)
  }

  func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    var context = runtimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
    if let tab = context.workspaceTab?.id, let pane = focus.paneID(in: tab),
      context.selectedPane?.id == pane
    {
      context.keyboardOwnerPane = context.selectedPane
    }
    return context
  }

  func dispatch(
    _ request: ActionRequest, context: ActionContextSnapshot? = nil,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    guard actionRegistry.contains(id: request.id) else {
      return .unavailable(Self.unsupportedAction)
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
    let result = try await ActionDispatcher(registry: actionRegistry).dispatchAsync(
      request, context: context ?? actionContext(), confirmation: confirmation
    ) { [self] operation in
      if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
      return sessionPersistenceCoordinator.withActionMediatedObservationSuppression(
        for: request
      ) {
        if request.id == "pane.close" { return withRoutedPaneClose(perform: operation) }
        return operation()
      }
    }
    if let refusal = actionRefusal(request.id) { return .unavailable(refusal) }
    didDispatch(request, result: result)
    return result
  }

  private func didDispatch(_ request: ActionRequest, result: ActionDispatchResult) {
    guard !retired, case .succeeded = result else { return }
    sessionPersistenceCoordinator.recordDispatch(request: request, result: result)
    if request.id == "pane.rename" || request.id == "pane.clear_title" {
      sessionPersistenceCoordinator.scheduleWrite(reason: request.id.rawValue)
    }
    projection.refresh()
    switch request.id {
    case "workspace.select", "workspace.next", "workspace.previous", "workspace.create",
      "workspace.delete", "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous",
      "workspace_tab.goto", "workspace_tab.create", "workspace_tab.close":
      if isDisplayed { focusSelectedPane() }
    default: break
    }
  }

  var isDisplayed = false {
    didSet {
      panels.setActive(isDisplayed && servicesAvailable)
      if !isDisplayed {
        surfaceRegistry.surface(for: workspaceStore.selectedTabStore.selectedTabID)?.setActive(
          false)
      }
    }
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    guard servicesAvailable || allowsOfflineNavigation(id) else { return Self.offlineAction }
    return panels.actionRefusal(id)
  }

  // These actions select within the retained view and make no host service request.
  func allowsOfflineNavigation(_ id: ActionID) -> Bool {
    guard !retired else { return false }
    if ForwardedWorkspacePanels.sidebarActions.contains(id) { return true }
    switch id {
    case "workspace.select", "workspace.next", "workspace.previous",
      "workspace_tab.select", "workspace_tab.next", "workspace_tab.previous", "workspace_tab.goto",
      "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down",
      "pane.focus_in_slot":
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

  func claimFocus(
    _ paneID: PaneContentID, in tabID: WorkspaceTabID, realizeFocus: Bool = true
  ) -> ActionDispatchResult {
    guard !retired, let store = runtimeAccess.tabStore(containing: tabID),
      let pane = store.tabs.first(where: { $0.id == tabID })?
        .paneContents.first(where: { $0.id == paneID })
    else { return .unavailable(Self.offlineAction) }

    _ = store.selectPaneContent(paneID, in: tabID)
    focus.claim(paneID: paneID, tabID: tabID)
    surfaceRegistry.surface(for: tabID)?.setKeyboardFocusedPaneContentID(paneID)
    if realizeFocus, isDisplayed, pane.kind == .terminal,
      sessionPersistenceCoordinator.acceptsStructuralActions
    {
      terminalRuntimeRegistry.focus(paneID)
    }
    return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
  }

  func paneHasKeyboardFocus(_ paneID: PaneContentID, in tabID: WorkspaceTabID) -> Bool {
    focus.paneID(in: tabID) == paneID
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
      AnyView(Text(Self.unsupportedAction.reason).frame(maxWidth: .infinity, maxHeight: .infinity))
    }
    var renderer = terminalBootstrap.paneContentRenderer(
      renderFilePreview: placeholder, renderBrowser: placeholder, renderChanges: placeholder,
      onObservedFocus: { [weak self] paneID in
        guard let self, let tabID = runtimeAccess.paneOwner(for: paneID)?.workspaceTabID else {
          return
        }
        let result = claimFocus(paneID, in: tabID, realizeFocus: false)
        didDispatch(ActionRequest(id: "pane.focus"), result: result)
      })
    let renderTerminal = renderer.render
    renderer.render = { [weak self] request in
      guard request.kind == .terminal else { return placeholder(request) }
      guard let self else { return AnyView(EmptyView()) }
      return AnyView(
        ForwardedTerminalPane(
          writer: sessionWriter, content: { renderTerminal(request) }, reconnect: onReconnect))
    }

    let tabID = tab.id
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: tabID, layoutState: tab.layoutState, paneContents: tab.paneContents,
      reservePane: { store.reservePlaceholderPaneIdentity(for: tabID, inheritingFrom: $0) },
      applySnapshot: { [weak self] snapshot, pane in
        guard let self, sessionPersistenceCoordinator.acceptsStructuralActions else {
          return .rejected(Self.offlineAction.diagnosticCode)
        }
        guard pane == nil || pane?.kind == .terminal else {
          return .rejected(Self.unsupportedAction.diagnosticCode)
        }
        let result = store.applyBonsplitLayoutSnapshot(
          snapshot, to: tabID, appendingPaneContent: pane)
        if case .applied = result {
          if let pane { terminalBootstrap.prepare(pane, in: tabID) }
          sessionPersistenceCoordinator.recordObservedLayoutMutation(reason: "pane.layout.geometry")
        }
        return result
      },
      focusPaneContent: { [weak self] paneID in
        guard self?.retired == false else { return .notFound(paneID) }
        let result = store.selectPaneContent(paneID, in: tabID)
        if case .focused = result {
          self?.sessionPersistenceCoordinator.recordObservedFocusMutation(reason: "pane.focus")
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
      },
      dispatchAction: { [weak self] request, confirmation in
        self?.dispatch(request, confirmation: confirmation) ?? .unavailable(Self.offlineAction)
      },
      confirmAction: { prompt, _ in RuntimeLaunchBootstrap.confirmAction(prompt) },
      layoutLifecycleRecorder: lifecycle, paneContentRenderer: renderer)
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
    return store.closePaneContent(paneID, in: tabID)
  }

  func suspend() {
    guard !suspended else { return }
    suspended = true
    panels.setActive(false)
    sessionWriter.suspendForwardedWrites()
    // Resolve a pending capture before another graph loads this installation's view state.
    sessionPersistenceCoordinator.flush(reason: "remote_suspended")
  }

  func retire() {
    guard !retired else { return }
    retired = true
    panels.setActive(false)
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
}

private struct ForwardedTerminalPane: View {
  let writer: ServerSessionPersistence
  let content: () -> AnyView
  let reconnect: () -> Void

  var body: some View {
    if writer.acceptsStructuralActions {
      content()
    } else {
      VStack {
        Text("Remote server offline.")
        Button("Reconnect", action: reconnect)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
