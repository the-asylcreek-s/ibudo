import AppKit
import Bonsplit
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

typealias ActionPostDispatchObserver = @MainActor (ActionRequest, ActionDispatchResult) -> Void
typealias WorkspaceTabStoreMutationObserver =
  @MainActor (WorkspaceTabStoreMutationNotification) -> Void
typealias LocalFilePreviewChooser = @MainActor @Sendable (URL?) -> LocalFilePreviewChooserResult
typealias LocalFilePreviewRuntimeLoader = FilePreviewRuntimeLoader
typealias LocalFileTreeRuntimeLoader = FileTreeRuntimeLoader
typealias LocalFileWatchStarter = FileWatchRefreshCoordinator.StartWatching
typealias SnippetRuntimeLoader = @Sendable () async throws -> [Snippet]
typealias LocalControlEndpointFactory =
  @MainActor (
    LocalControlRuntimeIdentity, WorkspaceStore, CommandRoutingRuntime, RuntimeTraceRecorder,
    ActionPostDispatchObserver?, @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    LocalControlNvimProviderLifecycle, LocalControlTmuxIdentityLifecycle
  ) throws ->
  LocalControlEndpointLifecycle?

enum LocalFilePreviewChooserResult: Equatable {
  case selected(LocalFileLocation)
  case cancelled
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

@MainActor
extension WorkspaceStore {
  func selectedWorkspaceActionContext() -> WorkspaceActionContext? {
    guard let workspace = selectedWorkspace else {
      return nil
    }
    return WorkspaceActionContext(
      id: workspace.id,
      index: workspace.displayIndex,
      name: workspace.name
    )
  }
}

struct WorkspaceTabStoreMutationNotification {
  let workspaceTabAction: ActionRequest
  let result: ActionDispatchResult
  let persistsSession: Bool
  let removedTerminalPaneIDs: [PaneContentID]

  init(
    workspaceTabAction: ActionRequest,
    result: ActionDispatchResult,
    persistsSession: Bool = true,
    removedTerminalPaneIDs: [PaneContentID] = []
  ) {
    self.workspaceTabAction = workspaceTabAction
    self.result = result
    self.persistsSession = persistsSession
    self.removedTerminalPaneIDs = removedTerminalPaneIDs
  }
}

@MainActor
private final class LocalControlEndpointEnvironmentReference {
  var endpoint: LocalControlEndpointLifecycle?
}

@MainActor
final class PaneKeyboardFocusState {
  private var owner: (tabID: WorkspaceTabID, paneID: PaneContentID)?

  func claim(paneID: PaneContentID, tabID: WorkspaceTabID) {
    owner = (tabID, paneID)
  }

  func clear() {
    owner = nil
  }

  func paneID(in tabID: WorkspaceTabID) -> PaneContentID? {
    guard owner?.tabID == tabID else {
      return nil
    }
    return owner?.paneID
  }
}

@MainActor
private final class FocusTabActionContextProvider {
  var lookup: @MainActor (WorkspaceTabID, String?) -> ActionContextSnapshot? = { _, _ in nil }

  func context(tabID: WorkspaceTabID, focusedWindowID: String?) -> ActionContextSnapshot? {
    lookup(tabID, focusedWindowID)
  }
}

enum WorkspaceDeletionRuntimeResult: Equatable {
  case deleted(WorkspaceID, selectedWorkspaceID: WorkspaceID)
  case protectedDefault(WorkspaceID)
  case notFound(WorkspaceID)
  case stalePlan(WorkspaceID)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(TerminalRuntimeFailure)
}

@MainActor
struct WorkspaceRuntimeAccess {
  let workspaceStore: WorkspaceStore
  let bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let terminalContextProviders: @MainActor () -> TerminalContextProviderStoreSnapshot

  var selectedTabStore: WorkspaceTabStore {
    workspaceStore.selectedTabStore
  }

  func tabStore(containing tabID: WorkspaceTabID) -> WorkspaceTabStore? {
    workspaceStore.workspace(containingTabID: tabID)?.tabStore
  }

  func paneOwner(for paneContentID: PaneContentID) -> WorkspaceRuntimeOwner? {
    workspaceStore.workspace(containingPaneContentID: paneContentID)
  }

  func selectedActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let workspace = workspaceStore.selectedWorkspaceActionContext()
    return selectedTabStore.actionContext(
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      terminalContextProviders: terminalContextProviders()
    )
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot? {
    guard
      let workspace = workspaceStore.workspaceActionContext(containingTabID: tabID),
      let tabStore = tabStore(containing: tabID)
    else {
      return nil
    }
    return tabStore.actionContext(
      tabID: tabID,
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      terminalContextProviders: terminalContextProviders()
    )
  }

  func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    bonsplitSurfaceRegistry.surface(for: selectedTabStore.selectedTabID)
  }
}

@MainActor
final class IbudoRuntime {
  let configuration: ConfigurationBootstrapResult?
  let database: AppDatabase
  let activityEventStore: ActivityEventStore
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let commandRoutingRuntime: CommandRoutingRuntime
  let workspaceTabLifecycleRecorder: WorkspaceTabLifecycleRecording
  let workspaceStore: WorkspaceStore
  let workspaceRuntimeAccess: WorkspaceRuntimeAccess
  let terminalRuntimeRegistry: TerminalRuntimeRegistry
  let terminalRuntimeBootstrap: TerminalRuntimeBootstrap
  let terminalMetadataCoordinator: TerminalMetadataCoordinator
  let terminalExitRouter: TerminalExitRouter
  let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let filePreviewRuntimeStore: FilePreviewRuntimeStore
  let fileTreeRuntimeStore: FileTreeRuntimeStore
  let fileSearchRuntimeStore: FileSearchRuntimeStore
  let gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore
  let fileWatchRefreshCoordinator: FileWatchRefreshCoordinator
  let browserRuntimeStore: BrowserRuntimeStore
  let browserExternalURLOpener: BrowserExternalURLOpener
  let snippetStore: SnippetStore
  let snippetLoader: SnippetRuntimeLoader
  let actionDispatcher: ActionDispatcher
  let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  let localControlEndpoint: LocalControlEndpointLifecycle?
  let localPortDiscoveryStore: LocalPortDiscoveryStore
  let commandUsageStore: CommandUsageStore
  private let usageScoreCache: CommandUsageScoreCache
  let commandPaletteController: CommandPaletteController
  let focusTransitionCoordinator: FocusTransitionCoordinator
  let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  let nvimRPCClient: any NvimRPCClient
  let postDispatchObserver: ActionPostDispatchObserver?
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  private var terminalContextProviderStore: TerminalContextProviderStore
  private let paneKeyboardFocusState: PaneKeyboardFocusState
  private let tmuxIdentityRegistry: TmuxIdentityRegistry
  private let tmuxContextProvider: TmuxContextProvider
  private let tmuxNow: @MainActor @Sendable () -> Date
  private let tmuxNavigationWait: @Sendable (DispatchSemaphore, TimeInterval) -> Bool
  private var scheduledTmuxRefreshTasks: [PaneContentID: Task<Void, Never>] = [:]
  private var pendingTmuxSelectionTasks: [UUID: Task<Void, Never>] = [:]
  private var pendingCwdSensitiveTmuxWorkCount = 0
  private var tmuxWorkWaiters: [CheckedContinuation<Void, Never>] = []
  private static let tmuxPaletteDispatchActionIDs: Set<ActionID> = [
    "tool.tmux.select_session",
    "tool.tmux.select_window",
    "tool.tmux.select_pane",
  ]
  private(set) var snippets: [Snippet]
  private(set) var snippetsLoadState: SnippetsPanelLoadState
  private var snippetLoadGeneration = 0
  private var workspaceDeletionConfirmedPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] =
      [:]
  private var workspaceDeletionPendingPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] =
      [:]
  private let pendingBrowserWebViewFocusRequests: PendingBrowserWebViewFocusRequests
  private var filePreviewReconcileTask: Task<Void, Never>?
  private var needsFilePreviewReconcile = false
  private var pendingFilePreviewWatchReconcile = FilePreviewWatchReconcile.none
  private var fileTreeReconcileTask: Task<Void, Never>?
  private var needsFileTreeReconcile = false
  private var needsFileTreeWatchReconcile = false
  private var isReconcilingFileWatchSubscriptions = false
  private var needsFileWatchSubscriptionReconcile = false

  private enum FilePreviewWatchReconcile: Int {
    case none
    case preview
    case all
  }

  fileprivate init(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    activityEventStore: ActivityEventStore,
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
    fileWatchRefreshCoordinator: FileWatchRefreshCoordinator,
    browserRuntimeStore: BrowserRuntimeStore,
    browserExternalURLOpener: BrowserExternalURLOpener,
    snippetStore: SnippetStore,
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
    tmuxIdentityRegistry: TmuxIdentityRegistry = TmuxIdentityRegistry(),
    tmuxContextProvider: TmuxContextProvider = TmuxContextProvider(),
    tmuxNow: @escaping @MainActor @Sendable () -> Date = { Date() },
    tmuxNavigationWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool = {
      semaphore, timeout in
      semaphore.wait(timeout: .now() + timeout) == .success
    }
  ) {
    self.configuration = configuration
    self.database = database
    self.activityEventStore = activityEventStore
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.commandRoutingRuntime = commandRoutingRuntime
    self.workspaceTabLifecycleRecorder = workspaceTabLifecycleRecorder
    self.workspaceStore = workspaceStore
    self.workspaceRuntimeAccess = workspaceRuntimeAccess
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.terminalMetadataCoordinator = terminalMetadataCoordinator
    self.terminalExitRouter = terminalExitRouter
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.filePreviewRuntimeStore = filePreviewRuntimeStore
    self.fileTreeRuntimeStore = fileTreeRuntimeStore
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
    self.gitFocusedRepoRuntimeStore = gitFocusedRepoRuntimeStore
    self.fileWatchRefreshCoordinator = fileWatchRefreshCoordinator
    self.browserRuntimeStore = browserRuntimeStore
    self.browserExternalURLOpener = browserExternalURLOpener
    self.snippetStore = snippetStore
    self.snippetLoader = snippetLoader
    self.snippets = snippets
    self.snippetsLoadState = snippetsLoadState
    self.actionDispatcher = actionDispatcher
    self.localControlRuntimeIdentity = localControlRuntimeIdentity
    self.localControlEndpoint = localControlEndpoint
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
    self.terminalContextProviderStore = terminalContextProviderStore
    self.paneKeyboardFocusState = paneKeyboardFocusState
    self.pendingBrowserWebViewFocusRequests = pendingBrowserWebViewFocusRequests
    self.tmuxIdentityRegistry = tmuxIdentityRegistry
    self.tmuxContextProvider = tmuxContextProvider
    self.tmuxNow = tmuxNow
    self.tmuxNavigationWait = tmuxNavigationWait
  }

  var selectedWorkspaceTabStore: WorkspaceTabStore {
    workspaceRuntimeAccess.selectedTabStore
  }

  var workspaceTabStore: WorkspaceTabStore {
    selectedWorkspaceTabStore
  }

  func tabStore(containing tabID: WorkspaceTabID) -> WorkspaceTabStore? {
    workspaceRuntimeAccess.tabStore(containing: tabID)
  }

  func paneOwner(for paneContentID: PaneContentID) -> WorkspaceRuntimeOwner? {
    workspaceRuntimeAccess.paneOwner(for: paneContentID)
  }

  func paneKeyboardOwner(in tabID: WorkspaceTabID) -> PaneContentID? {
    paneKeyboardFocusState.paneID(in: tabID)
  }

  func hasPendingBrowserWebViewFocus(for paneID: PaneContentID) -> Bool {
    pendingBrowserWebViewFocusRequests.contains(paneID)
  }

  func attemptPendingBrowserWebViewFocus(for paneID: PaneContentID) -> BrowserWebViewFocusOutcome? {
    guard pendingBrowserWebViewFocusRequests.contains(paneID),
      isKeyboardFocusedBrowserPane(paneID)
    else {
      return nil
    }
    guard !browserRuntimeFocusWouldStealBrowserAddressTextInput() else {
      return nil
    }
    guard let handle = browserRuntimeStore.handle(for: paneID) else {
      return nil
    }
    let outcome = handle.webView.focus()
    if outcome == .focused {
      pendingBrowserWebViewFocusRequests.remove(paneID)
    }
    return outcome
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

  func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    workspaceRuntimeAccess.selectedBonsplitSurface()
  }

  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let context = currentActionContextSnapshot(focusedWindowID: focusedWindowID)
    recordTerminalContextTrace(in: context)
    scheduleTmuxContextRefreshIfNeeded(in: context)
    return context
  }

  private func currentActionContextSnapshot(
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    actionContextWithGitRepoContext(
      actionContextWithPaneKeyboardOwner(
        workspaceRuntimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
      )
    )
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot? {
    workspaceRuntimeAccess.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
      .map(actionContextWithPaneKeyboardOwner)
      .map(actionContextWithGitRepoContext)
  }

  private func isKeyboardFocusedBrowserPane(_ paneID: PaneContentID) -> Bool {
    guard let owner = paneOwner(for: paneID), let tabID = owner.workspaceTabID else {
      return false
    }
    guard paneKeyboardFocusState.paneID(in: tabID) == paneID else {
      return false
    }
    return refreshedPaneContext(paneID: paneID, tabID: tabID)?.kind == .browser
  }

  func focusPaneKeyboardOwner(
    _ paneID: PaneContentID,
    tabID explicitTabID: WorkspaceTabID? = nil,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason,
    scheduleFileWatchReconcile: Bool = true
  ) -> ActionDispatchResult {
    guard
      let tabID = explicitTabID ?? paneOwner(for: paneID)?.workspaceTabID
        ?? context.workspaceTab?.id
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane focus target is no longer available.",
          diagnosticCode: "pane_focus_target_missing"
        ))
    }

    var focusContext =
      actionContext(tabID: tabID, focusedWindowID: context.focusedWindowID)
      ?? context
    guard let paneContext = refreshedPaneContext(paneID: paneID, tabID: tabID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane focus target is no longer available.",
          diagnosticCode: "pane_focus_target_missing"
        ))
    }
    focusContext.keyboardOwnerPane = paneContext
    focusContext.selectedPane = paneContext
    focusContext.deliveryTargetPane = paneContext
    focusContext.lastTerminalLikePane =
      refreshedTerminalLikeContext(paneID: paneID, tabID: tabID)
      ?? focusContext.lastTerminalLikePane

    let result = focusTransitionCoordinator.focusPane(
      paneID,
      context: focusContext,
      reason: reason
    )
    if scheduleFileWatchReconcile, case .succeeded = result {
      scheduleFileWatchSubscriptionReconcile()
    }
    return result
  }

  func restoreSelectedSessionFocus() {
    let store = selectedWorkspaceTabStore
    guard
      let tab = store.tabs.first(where: { $0.id == store.selectedTabID }),
      let paneID = tab.focusState.selectedPaneContentID,
      tab.paneContents.contains(where: { $0.id == paneID })
    else {
      return
    }

    _ = focusPaneKeyboardOwner(
      paneID,
      tabID: tab.id,
      context: currentActionContext(),
      reason: .sessionRestore
    )
  }

  func focusObservedTerminalPane(
    _ paneID: PaneContentID,
    focusedWindowID: String?
  ) -> ActionDispatchResult {
    focusPaneKeyboardOwner(
      paneID,
      context: currentActionContext(focusedWindowID: focusedWindowID),
      reason: .paneFocusAction
    )
  }

  func paneHasKeyboardFocus(
    _ paneID: PaneContentID,
    tabID: WorkspaceTabID,
    context: ActionContextSnapshot
  ) -> Bool {
    let focusContext =
      actionContext(tabID: tabID, focusedWindowID: context.focusedWindowID)
      ?? context
    guard focusContext.keyboardOwnerPane?.id == paneID else {
      return false
    }
    if let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID) {
      guard surface.isKeyboardFocusedPaneContentID(paneID) else { return false }
    }
    if focusContext.keyboardOwnerPane?.kind.isTerminalLike == true {
      return terminalRuntimeRegistry.focusedPaneID == paneID
    }
    return true
  }

  func contextForCwdSensitiveAction(
    focusedWindowID: String? = nil
  ) async -> ActionContextSnapshot {
    let context = workspaceRuntimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
    let target = tmuxRefreshTarget(in: context)
    if let target, canRefreshTmuxContext(for: target) {
      await refreshTmuxContextForCwdSensitiveAction(target)
    }
    var refreshedContext = workspaceRuntimeAccess.selectedActionContext(
      focusedWindowID: focusedWindowID)
    if let target,
      let refreshedTarget = tmuxRefreshTarget(in: refreshedContext),
      !tmuxRefreshTargetsMatch(target, refreshedTarget),
      canRefreshTmuxContext(for: refreshedTarget)
    {
      await refreshTmuxContextForCwdSensitiveAction(refreshedTarget)
      refreshedContext = workspaceRuntimeAccess.selectedActionContext(
        focusedWindowID: focusedWindowID)
    }
    recordTerminalContextTrace(in: refreshedContext)
    return refreshedContext
  }

  func contextForCwdSensitiveAction(
    from context: ActionContextSnapshot
  ) async -> ActionContextSnapshot {
    let target = tmuxRefreshTarget(in: context)
    if let target, canRefreshTmuxContext(for: target) {
      await refreshTmuxContextForCwdSensitiveAction(target)
    }
    let refreshedContext = refreshedActionContext(preserving: context)
    recordTerminalContextTrace(in: refreshedContext)
    return refreshedContext
  }

  private func refreshTmuxContextForCwdSensitiveAction(
    _ target: (id: PaneContentID, kind: PaneKind)
  ) async {
    if let scheduledRefresh = scheduledTmuxRefreshTasks[target.id] {
      await scheduledRefresh.value
      return
    }
    await refreshTmuxTerminalContext(for: target.id, paneKind: target.kind, now: tmuxNow())
  }

  func refreshLocalPorts(
    reason: LocalPortRefreshReason = .manual,
    focusedWindowID: String? = nil,
    force: Bool = false
  ) async -> LocalPortRefreshOutcome {
    let context = workspaceRuntimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
    return await localPortDiscoveryStore.refresh(
      reason: reason,
      context: localPortRequestContext(from: context),
      force: force
    )
  }

  func needsCwdSensitiveActionPreflight(for context: ActionContextSnapshot) -> Bool {
    guard let target = tmuxRefreshTarget(in: context) else {
      return false
    }
    return canRefreshTmuxContext(for: target)
  }

  private func localPortRequestContext(
    from context: ActionContextSnapshot
  ) -> LocalPortRequestContext {
    let terminalContext =
      context.keyboardOwnerPane?.resolvedTerminalContext
      ?? context.lastTerminalLikePane?.resolvedTerminalContext
    let sshContext = terminalContext.flatMap {
      sshTerminalContext(for: $0.paneContentID, in: context.workspaceTab?.id)
    }
    return LocalPortRequestContext(
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneContentID: terminalContext?.paneContentID,
      localCWD: terminalContext?.localCWD,
      remoteContextState: Self.localPortRemoteContext(from: terminalContext, sshContext: sshContext)
    )
  }

  private func sshTerminalContext(
    for paneID: PaneContentID,
    in tabID: WorkspaceTabID?
  ) -> SSHTerminalPaneContext? {
    let store = tabID.flatMap { tabStore(containing: $0) } ?? selectedWorkspaceTabStore
    let tab = tabID.flatMap { id in store.tabs.first { $0.id == id } } ?? store.selectedTab
    return tab?.paneContents.first { $0.id == paneID }?.sshTerminalContext
  }

  private static func localPortRemoteContext(
    from terminalContext: ResolvedTerminalContextSnapshot?,
    sshContext: SSHTerminalPaneContext?
  ) -> LocalPortRemoteContextState? {
    guard let remoteCWD = terminalContext?.remoteCWD else {
      return nil
    }
    return LocalPortRemoteContextState(
      requestedRemoteCWD: remoteCWD.trust == .requested ? remoteCWD : nil,
      reportedRemoteCWD: remoteCWD.trust == .reported ? remoteCWD : nil,
      connectionState: sshContext?.connectionState ?? .idle,
      capabilityState: sshContext?.remoteCapabilityState ?? .notStarted
    )
  }

  func needsTmuxPaletteDispatchContextPreflight(
    for request: ActionRequest,
    context: ActionContextSnapshot
  ) -> Bool {
    guard Self.tmuxPaletteDispatchActionIDs.contains(request.id),
      let target = tmuxPaletteDispatchRefreshTarget(for: request, context: context),
      canRefreshTmuxContext(for: target)
    else {
      return false
    }
    return currentTmuxProvider(for: target.id, now: tmuxNow()).status == .stale
  }

  private func tmuxPaletteDispatchRefreshTarget(
    for request: ActionRequest,
    context: ActionContextSnapshot
  ) -> (id: PaneContentID, kind: PaneKind)? {
    if let payload = request.payload["pane_id"] {
      guard case .string(let value) = payload, !value.isEmpty else {
        return nil
      }
      let paneID = PaneContentID(value)
      guard let kind = paneKind(for: paneID, in: context) else {
        return nil
      }
      return (paneID, kind)
    }
    return tmuxRefreshTarget(in: context)
  }

  private func refreshedActionContext(
    preserving context: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    guard let tabID = context.workspaceTab?.id else {
      return context
    }
    let refreshed =
      workspaceRuntimeAccess.actionContext(
        tabID: tabID,
        focusedWindowID: context.focusedWindowID
      ) ?? context
    let keyboardOwnerPane =
      context.keyboardOwnerPane.flatMap { pane in
        refreshedPaneContext(paneID: pane.id, tabID: tabID)
      } ?? context.keyboardOwnerPane
    let selectedPane =
      context.selectedPane.flatMap { pane in
        refreshedPaneContext(paneID: pane.id, tabID: tabID)
      } ?? context.selectedPane
    let deliveryTargetPane =
      context.deliveryTargetPane.flatMap { pane in
        refreshedPaneContext(paneID: pane.id, tabID: tabID)
      } ?? context.deliveryTargetPane
    let lastTerminalLikePane =
      context.lastTerminalLikePane.flatMap { pane in
        refreshedTerminalLikeContext(paneID: pane.id, tabID: tabID)
      } ?? context.lastTerminalLikePane
    var updated = ActionContextSnapshot(
      focusedWindowID: context.focusedWindowID,
      modalState: refreshed.modalState,
      configState: refreshed.configState,
      keymapState: refreshed.keymapState,
      workspace: refreshed.workspace ?? context.workspace,
      workspaceTab: refreshed.workspaceTab ?? context.workspaceTab,
      keyboardOwnerPane: keyboardOwnerPane,
      selectedPane: selectedPane,
      deliveryTargetPane: deliveryTargetPane,
      lastTerminalLikePane: lastTerminalLikePane,
      activePanelMode: refreshed.activePanelMode,
      selectedPanelItemID: refreshed.selectedPanelItemID
    )
    updated.repo = gitRepoActionContext(for: updated.workspaceTab?.id, matching: updated)
    return updated
  }

  private func actionContextWithPaneKeyboardOwner(
    _ context: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    guard
      let tabID = context.workspaceTab?.id,
      let paneID = paneKeyboardFocusState.paneID(in: tabID)
    else {
      return context
    }
    guard let keyboardOwnerPane = refreshedPaneContext(paneID: paneID, tabID: tabID) else {
      paneKeyboardFocusState.clear()
      return context
    }
    var updated = context
    updated.keyboardOwnerPane = keyboardOwnerPane
    return updated
  }

  private func actionContextWithGitRepoContext(
    _ context: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    var updated = context
    updated.repo = gitRepoActionContext(for: context.workspaceTab?.id, matching: context)
    return updated
  }

  private func gitRepoActionContext(
    for tabID: WorkspaceTabID?,
    matching actionContext: ActionContextSnapshot
  ) -> RepoActionContext? {
    guard let context = resolvedGitContext(for: tabID, matching: actionContext) else {
      return nil
    }
    return RepoActionContext(
      root: context.repoRoot,
      branch: context.snapshot?.branch.currentName,
      hasStagedChanges: context.snapshot?.workingTree.hasStagedChanges ?? false,
      hasUnstagedChanges: context.snapshot?.workingTree.hasUnstagedChanges ?? false,
      selectedTarget: nil
    )
  }

  private func resolvedGitContext(
    for tabID: WorkspaceTabID?,
    matching actionContext: ActionContextSnapshot
  ) -> GitFocusedRepoContext? {
    guard
      let tabID,
      let context = gitFocusedRepoRuntimeStore.model(for: tabID)?.state.resolvedContext
    else {
      return nil
    }
    guard gitContext(context, matches: actionContext) else {
      return nil
    }
    return context
  }

  private func gitContext(
    _ context: GitFocusedRepoContext,
    matches actionContext: ActionContextSnapshot
  ) -> Bool {
    guard
      actionContext.workspace?.id == context.workspaceID,
      actionContext.workspaceTab?.id == context.workspaceTabID,
      let pane = actionContext.lastTerminalLikePane,
      pane.id == context.sourcePaneContentID,
      let resolved = pane.resolvedTerminalContext,
      resolved.workspaceID == context.workspaceID,
      resolved.workspaceTabID == context.workspaceTabID,
      resolved.paneContentID == context.sourcePaneContentID,
      resolved.paneKind != .sshTerminal,
      resolved.remoteCWD == nil,
      resolved.localCWD == context.localCWD,
      resolved.cwdSource == context.cwdSource,
      resolved.providerGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }

  private func refreshedPaneContext(
    paneID: PaneContentID,
    tabID: WorkspaceTabID
  ) -> PaneActionContext? {
    guard
      let owner = paneOwner(for: paneID),
      owner.workspaceTabID == tabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID })
    else {
      return nil
    }
    let terminalContext =
      pane.kind.isTerminalLike
      ? TerminalContextResolver.resolve(
        pane: pane,
        workspaceID: owner.workspaceID,
        workspaceTabID: tabID,
        providers: terminalContextProviderStore.snapshot(),
        now: tmuxNow()
      )
      : nil
    return PaneActionContext(
      id: pane.id,
      index: pane.displayIndex,
      kind: pane.kind,
      title: pane.effectiveTitle,
      localCWD: terminalContext?.localCWD,
      remoteCWD: terminalContext?.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  private func refreshedTerminalLikeContext(
    paneID: PaneContentID,
    tabID: WorkspaceTabID
  ) -> TerminalLikeActionContext? {
    guard
      let owner = paneOwner(for: paneID),
      owner.workspaceTabID == tabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind.isTerminalLike })
    else {
      return nil
    }
    let terminalContext = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: owner.workspaceID,
      workspaceTabID: tabID,
      providers: terminalContextProviderStore.snapshot(),
      now: tmuxNow()
    )
    return TerminalLikeActionContext(
      id: pane.id,
      sourcePaneTitle: pane.effectiveTitle,
      sourcePaneIndex: pane.displayIndex,
      localCWD: terminalContext.localCWD,
      remoteCWD: terminalContext.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalContextProviderStore.snapshot()
  }

  func recordNvimTerminalContextProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalContextProviderStore.recordNvimProvider(
      nvimProvider(provider, mergingTmuxIdentityFor: paneID),
      for: paneID
    )
    terminalContextProviderDidMutate()
  }

  func recordNvimRegistration(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = terminalContextProviderStore.generation
    terminalContextProviderStore.recordNvimRegistration(
      nvimProvider(provider, mergingTmuxIdentityFor: paneID),
      for: paneID
    )
    let didMutate = terminalContextProviderStore.generation != generation
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func recordNvimUpdate(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = terminalContextProviderStore.generation
    terminalContextProviderStore.recordNvimUpdate(
      nvimProvider(provider, mergingTmuxIdentityFor: paneID),
      for: paneID
    )
    let didMutate = terminalContextProviderStore.generation != generation
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func recordNvimHeartbeat(
    instanceID: String,
    lastSeenAt: Date,
    staleAfter: TimeInterval,
    receivedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = terminalContextProviderStore.generation
    terminalContextProviderStore.recordNvimHeartbeat(
      instanceID: instanceID,
      lastSeenAt: lastSeenAt,
      receivedAt: receivedAt,
      staleAfter: staleAfter,
      for: paneID
    )
    let didMutate = terminalContextProviderStore.generation != generation
    let didMergeNvimProvider =
      tmuxIdentityHint(for: paneID).map(mergeNvimTmuxPaneID(from:)) ?? false
    if didMutate || didMergeNvimProvider {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate || didMergeNvimProvider
  }

  private func nvimProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    mergingTmuxIdentityFor paneID: PaneContentID
  ) -> NvimTerminalContextProviderSnapshot {
    guard let tmuxPaneID = tmuxIdentityHint(for: paneID)?.tmuxPaneID,
      provider.tmuxPaneID?.isEmpty ?? true
    else {
      return provider
    }
    var mergedProvider = provider
    mergedProvider.tmuxPaneID = tmuxPaneID
    return mergedProvider
  }

  private func mergeNvimTmuxPaneID(from hint: TmuxTerminalIdentityHint) -> Bool {
    var provider = terminalContextProviderStore.snapshot().nvimProvider(for: hint.paneContentID)
    guard provider.instanceID?.isEmpty == false, provider.tmuxPaneID?.isEmpty ?? true else {
      return false
    }
    provider.tmuxPaneID = hint.tmuxPaneID
    terminalContextProviderStore.recordNvimProvider(provider, for: hint.paneContentID)
    return true
  }

  func unregisterNvimProvider(instanceID: String, for paneID: PaneContentID) -> Bool {
    let generation = terminalContextProviderStore.generation
    terminalContextProviderStore.unregisterNvimProvider(instanceID: instanceID, for: paneID)
    let didMutate = terminalContextProviderStore.generation != generation
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func recordTmuxTerminalContextProvider(
    _ provider: TmuxTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalContextProviderStore.recordTmuxProvider(provider, for: paneID)
    terminalContextProviderDidMutate()
  }

  func recordTmuxIdentityHint(_ hint: TmuxTerminalIdentityHint, instanceID: String) -> Bool {
    recordTmuxIdentityHintResult(hint, instanceID: instanceID).isAccepted
  }

  func recordTmuxIdentityHintResult(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> TmuxIdentityRecordResult {
    let generation = tmuxIdentityRegistry.generation
    let result = tmuxIdentityRegistry.register(hint, instanceID: instanceID)
    let didMutate = result.didMutate && tmuxIdentityRegistry.generation != generation
    let didMergeNvimProvider = mergeNvimTmuxPaneID(from: hint)
    if didMutate {
      terminalContextProviderStore.removeTmuxProvider(for: hint.paneContentID)
    }
    if didMutate || didMergeNvimProvider {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return result
  }

  func updateTmuxIdentityHint(_ hint: TmuxTerminalIdentityHint, instanceID: String) -> Bool {
    updateTmuxIdentityHintResult(hint, instanceID: instanceID).isAccepted
  }

  func updateTmuxIdentityHintResult(
    _ hint: TmuxTerminalIdentityHint,
    instanceID: String
  ) -> TmuxIdentityRecordResult {
    let generation = tmuxIdentityRegistry.generation
    let result = tmuxIdentityRegistry.update(hint, instanceID: instanceID)
    let didMutate = result.didMutate && tmuxIdentityRegistry.generation != generation
    let didMergeNvimProvider = mergeNvimTmuxPaneID(from: hint)
    if didMutate {
      terminalContextProviderStore.removeTmuxProvider(for: hint.paneContentID)
    }
    if didMutate || didMergeNvimProvider {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return result
  }

  func refreshTmuxIdentityHint(
    instanceID: String,
    observedAt: Date,
    for paneID: PaneContentID
  ) -> Bool {
    guard tmuxIdentityRegistry.hasMatchingInstance(instanceID, for: paneID) else {
      return false
    }
    tmuxIdentityRegistry.heartbeat(instanceID: instanceID, observedAt: observedAt, for: paneID)
    return true
  }

  func unregisterTmuxIdentityHint(instanceID: String, for paneID: PaneContentID) -> Bool {
    let generation = tmuxIdentityRegistry.generation
    tmuxIdentityRegistry.unregister(instanceID: instanceID, for: paneID)
    let didMutate = tmuxIdentityRegistry.generation != generation
    if didMutate {
      terminalContextProviderStore.removeTmuxProvider(for: paneID)
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
  }

  func tmuxIdentityHint(for paneID: PaneContentID) -> TmuxTerminalIdentityHint? {
    tmuxIdentityRegistry.identityHint(for: paneID)
  }

  func refreshFocusedTmuxTerminalContext(now: Date? = nil) async {
    let context = workspaceRuntimeAccess.selectedActionContext()
    await refreshTmuxTerminalContext(in: context, now: now ?? tmuxNow())
  }

  func waitForPendingTmuxWork() async {
    while true {
      let tasks = Array(scheduledTmuxRefreshTasks.values) + Array(pendingTmuxSelectionTasks.values)
      if tasks.isEmpty, pendingCwdSensitiveTmuxWorkCount == 0 {
        return
      }
      for task in tasks {
        await task.value
      }
      if pendingCwdSensitiveTmuxWorkCount > 0 {
        await withCheckedContinuation { continuation in
          tmuxWorkWaiters.append(continuation)
        }
      }
    }
  }

  func waitForPendingCommandUsageWrites() async {
    await usageScoreCache.waitForPendingWrites()
  }

  func waitForPendingCommandUsageLoad() async {
    await usageScoreCache.waitForPendingLoad()
  }

  fileprivate func beginCwdSensitiveTmuxWork() {
    pendingCwdSensitiveTmuxWorkCount += 1
  }

  fileprivate func finishCwdSensitiveTmuxWork() {
    precondition(pendingCwdSensitiveTmuxWorkCount > 0)
    pendingCwdSensitiveTmuxWorkCount -= 1
    guard pendingCwdSensitiveTmuxWorkCount == 0 else {
      return
    }
    let waiters = tmuxWorkWaiters
    tmuxWorkWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  private func refreshTmuxTerminalContext(in context: ActionContextSnapshot, now: Date) async {
    guard let target = tmuxRefreshTarget(in: context) else {
      return
    }
    await refreshTmuxTerminalContext(for: target.id, paneKind: target.kind, now: now)
  }

  private func refreshTmuxTerminalContext(
    for paneID: PaneContentID,
    paneKind: PaneKind,
    now: Date,
    preferredClientTarget: String? = nil,
    normalizeActivePaneFromGeometry: Bool = false
  ) async {
    guard let owner = paneOwner(for: paneID), let workspaceTabID = owner.workspaceTabID else {
      return
    }
    let hint = tmuxIdentityRegistry.identityHint(for: paneID)
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    traceRecorder.recordQueryDetected(
      workspaceID: owner.workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      tmuxPaneID: hint?.tmuxPaneID
    )
    let refreshedProvider = await tmuxContextProvider.refresh(
      TmuxContextRefreshRequest(
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        paneKind: paneKind,
        hint: hint,
        preferredClientTarget: preferredClientTarget,
        previousProvider: terminalContextProviderStore.snapshot().tmuxProvider(for: paneID),
        now: now
      )
    )
    guard paneOwner(for: paneID)?.workspaceTabID == workspaceTabID else {
      return
    }
    let provider =
      normalizeActivePaneFromGeometry
      ? refreshedProvider.normalizedNavigationProvider() : refreshedProvider
    recordTmuxTerminalContextProvider(provider, for: paneID)
    switch provider.status {
    case .available:
      traceRecorder.recordQuerySucceeded(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider
      )
    case .stale:
      traceRecorder.recordQueryStale(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        diagnosticCode: provider.toolContext?.displayDetails.first
          ?? TmuxTerminalContextDiagnosticCode.staleContext.rawValue
      )
    default:
      traceRecorder.recordQueryFailed(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        diagnosticCode: provider.toolContext?.displayDetails.first
          ?? TmuxTerminalContextDiagnosticCode.commandFailed.rawValue
      )
    }
  }

  private func scheduleTmuxContextRefreshIfNeeded(in context: ActionContextSnapshot) {
    guard let target = tmuxRefreshTarget(in: context), target.kind == .terminal else {
      return
    }
    guard usableTmuxIdentityHintExists(for: target.id) else {
      return
    }
    let provider = currentTmuxProvider(for: target.id, now: tmuxNow())
    guard
      provider.status == .notRegistered || provider.status == .stale
        || provider.status == .unavailable
    else {
      return
    }
    guard scheduledTmuxRefreshTasks[target.id] == nil else {
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else {
        return
      }
      await self.refreshTmuxTerminalContext(in: context, now: self.tmuxNow())
      self.scheduledTmuxRefreshTasks.removeValue(forKey: target.id)
    }
    scheduledTmuxRefreshTasks[target.id] = task
  }

  fileprivate func scheduleTmuxContextRefreshIfNeeded(for paneID: PaneContentID) {
    guard currentPaneKind(for: paneID) == .terminal else {
      return
    }
    guard usableTmuxIdentityHintExists(for: paneID) else {
      return
    }
    let provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard
      provider.status == .notRegistered || provider.status == .stale
        || provider.status == .unavailable
    else {
      return
    }
    guard scheduledTmuxRefreshTasks[paneID] == nil else {
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else {
        return
      }
      await self.refreshTmuxTerminalContext(
        for: paneID,
        paneKind: .terminal,
        now: self.tmuxNow()
      )
      self.scheduledTmuxRefreshTasks.removeValue(forKey: paneID)
    }
    scheduledTmuxRefreshTasks[paneID] = task
  }

  private func tmuxRefreshTarget(in context: ActionContextSnapshot) -> (
    id: PaneContentID, kind: PaneKind
  )? {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind.isTerminalLike
    {
      return (deliveryTargetPane.id, deliveryTargetPane.kind)
    }
    guard
      let lastTerminalLikePane = context.lastTerminalLikePane,
      let kind = paneKind(for: lastTerminalLikePane.id, in: context)
    else {
      return nil
    }
    return (lastTerminalLikePane.id, kind)
  }

  private func canRefreshTmuxContext(for target: (id: PaneContentID, kind: PaneKind)) -> Bool {
    target.kind == .terminal && usableTmuxIdentityHintExists(for: target.id)
  }

  private func tmuxRefreshTargetsMatch(
    _ lhs: (id: PaneContentID, kind: PaneKind),
    _ rhs: (id: PaneContentID, kind: PaneKind)
  ) -> Bool {
    lhs.id == rhs.id && lhs.kind == rhs.kind
  }

  private func paneKind(for paneID: PaneContentID, in context: ActionContextSnapshot) -> PaneKind? {
    guard let tabID = context.workspaceTab?.id else {
      return nil
    }
    return tabStore(containing: tabID)?.tabs
      .first { $0.id == tabID }?
      .paneContents
      .first { $0.id == paneID }?
      .kind
  }

  private func currentPaneKind(for paneID: PaneContentID) -> PaneKind? {
    guard let owner = paneOwner(for: paneID), let tabID = owner.workspaceTabID else {
      return nil
    }
    return owner.tabStore.tabs
      .first { $0.id == tabID }?
      .paneContents
      .first { $0.id == paneID }?
      .kind
  }

  private func usableTmuxIdentityHintExists(for paneID: PaneContentID) -> Bool {
    guard let hint = tmuxIdentityRegistry.identityHint(for: paneID) else {
      return false
    }
    return hint.socketPath?.isEmpty == false || hint.socketName?.isEmpty == false
  }

  func selectTmuxSession(
    _ request: TmuxSelectSessionRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    dispatchTmuxSelection(
      actionID: "tool.tmux.select_session",
      paneID: request.paneID,
      targetID: request.tmuxSessionID,
      context: context
    ) { provider in
      guard provider.activeSessionID != request.tmuxSessionID else {
        return .noOp
      }
      guard provider.selectableSessions.contains(where: { $0.id == request.tmuxSessionID }) else {
        return .failed(.targetMissing)
      }
      guard
        let clientTarget = provider.clientIdentity?.clientTarget,
        !clientTarget.isEmpty
      else {
        return .failed(.clientIdentityUnavailable)
      }
      return .command(["switch-client", "-c", clientTarget, "-t", request.tmuxSessionID])
    }
  }

  func selectTmuxWindow(
    _ request: TmuxSelectWindowRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    dispatchTmuxSelection(
      actionID: "tool.tmux.select_window",
      paneID: request.paneID,
      targetID: request.tmuxWindowID,
      context: context
    ) { provider in
      guard provider.activeWindowID != request.tmuxWindowID else {
        return .noOp
      }
      guard
        let activeSessionID = provider.activeSessionID,
        provider.selectableWindows.contains(where: {
          $0.sessionID == activeSessionID && $0.id == request.tmuxWindowID
        })
      else {
        return .failed(.targetMissing)
      }
      return .command(["select-window", "-t", request.tmuxWindowID])
    }
  }

  func selectTmuxPane(
    _ request: TmuxSelectPaneRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    dispatchTmuxSelection(
      actionID: "tool.tmux.select_pane",
      paneID: request.paneID,
      targetID: request.tmuxPaneID,
      context: context
    ) { provider in
      guard provider.activePaneID != request.tmuxPaneID else {
        return .noOp
      }
      guard
        let activeSessionID = provider.activeSessionID,
        let activeWindowID = provider.activeWindowID,
        provider.selectablePanes.contains(where: {
          $0.sessionID == activeSessionID && $0.windowID == activeWindowID
            && $0.id == request.tmuxPaneID
        })
      else {
        return .failed(.targetMissing)
      }
      return .command(["select-pane", "-t", request.tmuxPaneID])
    }
  }

  func toolPaneNavigationBroker() -> ToolPaneNavigationBroker {
    ToolPaneNavigationBroker(
      moveNvimSplit: { [weak self] paneID, direction, context in
        self?.navigateNvimSplit(
          kind: .tryMove, paneID: paneID, direction: direction, context: context)
          ?? .unavailableEndpoint
      },
      moveTmuxPane: { [weak self] paneID, direction, context in
        self?.moveTmuxPaneForBroker(paneID: paneID, direction: direction, context: context)
          ?? .unavailableEndpoint
      },
      focusNvimEdge: { [weak self] paneID, direction, context in
        self?.navigateNvimSplit(
          kind: .focusEdge, paneID: paneID, direction: direction, context: context)
          ?? .unavailableEndpoint
      },
      selectTmuxEdgePane: { [weak self] paneID, incomingEdge in
        self?.selectTmuxEdgePaneForBroker(paneID: paneID, incomingEdge: incomingEdge)
          ?? .unavailableEndpoint
      },
      focusIbudoPane: { [weak self] tabID, paneID, context in
        guard let self else {
          return .unavailable(
            ActionUnavailable(
              reason: "Pane focus runtime is unavailable.",
              diagnosticCode: "missing_focus_transition_coordinator"
            ))
        }
        return self.focusPaneKeyboardOwner(
          paneID,
          tabID: tabID,
          context: context,
          reason: .paneFocusAction
        )
      },
      targetEntryContext: { [weak self] tabID, focusedWindowID in
        self?.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
      },
      traceRecorder: ToolPaneNavigationTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    )
  }

  private func moveTmuxPaneForBroker(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    guard paneKind(for: paneID, in: context) == .terminal else {
      return .unavailableEndpoint
    }
    let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard usableTmuxIdentityHintExists(for: paneID) else {
      return .unavailableEndpoint
    }
    guard cachedProvider.status == .available || cachedProvider.status == .stale else {
      return .unavailableEndpoint
    }
    guard
      let provider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: cachedProvider,
        preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
      traceRecorder.recordNavigationFailed(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: cachedProvider,
        direction: direction,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
      )
      return .failedToolAction
    }
    guard provider.status == .available else {
      traceRecorder.recordNavigationFailed(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        direction: direction,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
      )
      return provider.status == .stale ? .failedToolAction : .unavailableEndpoint
    }
    guard let activePaneID = provider.navigationEffectiveActivePaneID else {
      return .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      traceRecorder.recordNavigationEdge(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        direction: direction
      )
      return .toolEdge
    }
    guard let targetPaneID = provider.adjacentPaneID(to: activePaneID, direction: direction) else {
      traceRecorder.recordNavigationEdge(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        direction: direction
      )
      return .toolEdge
    }
    guard
      let executableURL = tmuxContextProvider.executableResolver(),
      let selector = TmuxRuntimeServerSelector(provider: provider)
    else {
      return .unavailableHelper
    }

    let commandResult = runTmuxCommandForNavigation(
      executableURL: executableURL,
      argv: selector.argv + ["select-pane", "-t", targetPaneID]
    )
    guard case .success = commandResult else {
      traceRecorder.recordNavigationFailed(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        direction: direction,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
      )
      return .failedToolAction
    }

    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    guard
      let refreshedProvider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: provider,
        preferredClientTarget: provider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
      traceRecorder.recordNavigationFailed(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        direction: direction,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
      )
      return .failedToolAction
    }
    guard refreshedProvider.status == .available else {
      traceRecorder.recordNavigationFailed(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: refreshedProvider,
        direction: direction,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
      )
      return .failedToolAction
    }
    guard refreshedProvider.navigationEffectiveActivePaneID == targetPaneID else {
      traceRecorder.recordNavigationEdge(
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: refreshedProvider,
        direction: direction
      )
      return .toolEdge
    }
    traceRecorder.recordNavigationHandled(
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneID: paneID,
      provider: refreshedProvider,
      direction: direction
    )
    return .handledMovement
  }

  private func selectTmuxEdgePaneForBroker(
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection
  ) -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    let owner = paneOwner(for: paneID)
    let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    guard cachedProvider.status == .available || cachedProvider.status == .stale else {
      return .unavailableEndpoint
    }
    guard
      let provider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: cachedProvider,
        preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
      return .failedToolAction
    }
    guard provider.status == .available else {
      return provider.status == .stale ? .failedToolAction : .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      traceRecorder.recordNavigationEdge(
        workspaceID: owner?.workspaceID,
        workspaceTabID: owner?.workspaceTabID,
        paneID: paneID,
        provider: provider,
        direction: incomingEdge
      )
      return .toolEdge
    }
    guard let targetPaneID = provider.edgePaneID(for: incomingEdge) else {
      return .unavailableHelper
    }
    guard
      let executableURL = tmuxContextProvider.executableResolver(),
      let selector = TmuxRuntimeServerSelector(provider: provider)
    else {
      return .unavailableHelper
    }
    let commandResult = runTmuxCommandForNavigation(
      executableURL: executableURL,
      argv: selector.argv + ["select-pane", "-t", targetPaneID]
    )
    guard case .success = commandResult else {
      return .failedToolAction
    }
    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    guard
      let refreshedProvider = refreshTmuxProviderForNavigation(
        paneID: paneID,
        paneKind: .terminal,
        previousProvider: provider,
        preferredClientTarget: provider.clientIdentity?.clientTarget,
        now: tmuxNow()
      )
    else {
      return .failedToolAction
    }
    guard refreshedProvider.status == .available else {
      return refreshedProvider.status == .stale ? .failedToolAction : .unavailableEndpoint
    }
    guard refreshedProvider.navigationEffectiveActivePaneID == targetPaneID else {
      traceRecorder.recordNavigationEdge(
        workspaceID: owner?.workspaceID,
        workspaceTabID: owner?.workspaceTabID,
        paneID: paneID,
        provider: refreshedProvider,
        direction: incomingEdge
      )
      return .toolEdge
    }
    return .handledMovement
  }

  private func refreshTmuxProviderForNavigation(
    paneID: PaneContentID,
    paneKind: PaneKind,
    previousProvider: TmuxTerminalContextProviderSnapshot,
    preferredClientTarget: String?,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot? {
    guard let owner = paneOwner(for: paneID), let workspaceTabID = owner.workspaceTabID else {
      return nil
    }
    let request = TmuxContextRefreshRequest(
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      paneKind: paneKind,
      hint: tmuxIdentityRegistry.identityHint(for: paneID),
      preferredClientTarget: preferredClientTarget,
      previousProvider: previousProvider,
      now: now
    )
    let resultBox = TmuxNavigationRefreshResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let provider = tmuxContextProvider
    Task.detached(priority: .userInitiated) {
      let refreshedProvider = await provider.refresh(request)
      resultBox.set(refreshedProvider)
      semaphore.signal()
    }
    let refreshTimeout = tmuxContextProvider.timeout
    guard tmuxNavigationWait(semaphore, refreshTimeout) else {
      return nil
    }
    guard let refreshedProvider = resultBox.value else {
      return nil
    }
    guard paneOwner(for: paneID)?.workspaceTabID == workspaceTabID else {
      return nil
    }
    let navigationProvider = refreshedProvider.normalizedNavigationProvider()
    recordTmuxTerminalContextProvider(navigationProvider, for: paneID)
    return navigationProvider
  }

  private func runTmuxCommandForNavigation(
    executableURL: URL,
    argv: [String]
  ) -> TmuxCommandResult {
    let resultBox = TmuxNavigationCommandResultBox()
    let semaphore = DispatchSemaphore(value: 0)
    let runner = tmuxContextProvider.runner
    let request = TmuxCommandRequest(
      executableURL: executableURL,
      argv: argv,
      timeout: tmuxContextProvider.timeout
    )
    Task.detached(priority: .userInitiated) {
      let result = await runner.run(request)
      resultBox.set(result)
      semaphore.signal()
    }
    guard tmuxNavigationWait(semaphore, tmuxContextProvider.timeout) else {
      return .failure(.timeout)
    }
    return resultBox.value ?? .failure(.commandFailed(1))
  }

  func moveTmuxPane(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    let workspaceID = context.workspace?.id
    let workspaceTabID = context.workspaceTab?.id
    guard paneKind(for: paneID, in: context) == .terminal else {
      return .unavailableEndpoint
    }

    let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard usableTmuxIdentityHintExists(for: paneID) else {
      return .unavailableEndpoint
    }
    guard cachedProvider.status == .available || cachedProvider.status == .stale else {
      return .unavailableEndpoint
    }

    await refreshTmuxTerminalContext(
      for: paneID,
      paneKind: .terminal,
      now: tmuxNow(),
      preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
      normalizeActivePaneFromGeometry: true
    )
    let provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard provider.status == .available else {
      return provider.status == .stale ? .staleRequest : .unavailableEndpoint
    }
    guard let activePaneID = provider.navigationEffectiveActivePaneID else {
      return .unavailableEndpoint
    }
    guard !provider.isNavigationWindowZoomed else {
      traceRecorder.recordNavigationEdge(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        direction: direction
      )
      return .toolEdge
    }
    guard let targetPaneID = provider.adjacentPaneID(to: activePaneID, direction: direction) else {
      traceRecorder.recordNavigationEdge(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        direction: direction
      )
      return .toolEdge
    }
    guard let executableURL = tmuxContextProvider.executableResolver() else {
      return .unavailableHelper
    }
    guard let selector = TmuxRuntimeServerSelector(provider: provider) else {
      return .unavailableEndpoint
    }

    let request = TmuxCommandRequest(
      executableURL: executableURL,
      argv: selector.argv + ["select-pane", "-t", targetPaneID],
      timeout: tmuxContextProvider.timeout
    )
    let result = await tmuxContextProvider.runner.run(request)
    guard case .success = result else {
      traceRecorder.recordNavigationFailed(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        direction: direction,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue
      )
      return .failedToolAction
    }

    guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
    else {
      return .unavailableEndpoint
    }
    await refreshTmuxTerminalContext(
      for: paneID,
      paneKind: .terminal,
      now: tmuxNow(),
      preferredClientTarget: provider.clientIdentity?.clientTarget,
      normalizeActivePaneFromGeometry: true
    )
    let refreshedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard refreshedProvider.status == .available else {
      return refreshedProvider.status == .stale ? .staleRequest : .unavailableEndpoint
    }
    guard refreshedProvider.navigationEffectiveActivePaneID == targetPaneID else {
      traceRecorder.recordNavigationEdge(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: refreshedProvider,
        direction: direction
      )
      return .toolEdge
    }
    traceRecorder.recordNavigationHandled(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      provider: refreshedProvider,
      direction: direction
    )
    return .handledMovement
  }

  func moveNvimSplit(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    navigateNvimSplit(kind: .tryMove, paneID: paneID, direction: direction, context: context)
  }

  func focusNvimEdge(
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    navigateNvimSplit(kind: .focusEdge, paneID: paneID, direction: incomingEdge, context: context)
  }

  private func navigateNvimSplit(
    kind: NvimRPCNavigationKind,
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) -> ToolPaneNavigationResult {
    guard paneKind(for: paneID, in: context) == .terminal else {
      return .unavailableEndpoint
    }
    let nvimProvider = terminalContextProviderStore.snapshot().nvimProvider(for: paneID)
    guard
      nvimNavigationMatchesVisibleTmuxPane(
        paneID: paneID,
        context: context,
        nvimProvider: nvimProvider
      )
    else {
      return .unavailableEndpoint
    }
    if let resolvedInstanceID = RuntimeLaunchBootstrap.nvimResolvedInstanceID(
      for: paneID,
      context: context
    ) {
      if let instanceID = nvimProvider.instanceID, !instanceID.isEmpty,
        resolvedInstanceID != instanceID
      {
        return .sourceMismatch
      }
    }
    let target: RuntimeLaunchBootstrap.NvimOpenFileTarget
    switch RuntimeLaunchBootstrap.nvimOpenFileTarget(
      paneID: paneID.rawValue,
      context: context,
      runtime: self
    ) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return nvimNavigationUnavailableResult(unavailable.diagnosticCode)
    }
    guard target.provider.nvimCapabilities.contains(kind.requiredCapability) else {
      return .unavailableHelper
    }
    guard let rpcAddress = target.provider.rpcAddress, !rpcAddress.isEmpty else {
      return .unavailableEndpoint
    }
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      return .unavailableEndpoint
    }
    let request = NvimRPCNavigationRequest(
      kind: kind,
      rpcAddress: rpcAddress,
      paneID: target.paneID,
      instanceID: instanceID,
      direction: direction
    )
    let traceTarget = RuntimeLaunchBootstrap.nvimTraceTarget(runtime: self, target: target)
    switch nvimRPCClient.navigate(request) {
    case .success(.handled):
      traceTarget?.recordNavigationHandled(kind: kind, direction: direction)
      return .handledMovement
    case .success(.edge):
      traceTarget?.recordNavigationEdge(kind: kind, direction: direction)
      return .toolEdge
    case .success(.unavailable):
      return .unavailableEndpoint
    case .failure(.unavailable):
      return .unavailableEndpoint
    case .failure(.timeout):
      traceTarget?.recordNavigationFailed(kind: kind, direction: direction)
      return .failedToolAction
    case .failure(.rejected(let detail)):
      traceTarget?.recordNavigationFailed(kind: kind, direction: direction)
      return detail.localizedCaseInsensitiveContains("mismatch")
        ? .sourceMismatch : .failedToolAction
    }
  }

  private func nvimNavigationUnavailableResult(_ diagnosticCode: String?)
    -> ToolPaneNavigationResult
  {
    switch diagnosticCode {
    case NvimTerminalContextDiagnosticCode.instanceStale.rawValue:
      .staleRequest
    case ToolPaneNavigationDiagnosticCase.rejectedSourceMismatch.rawValue:
      .sourceMismatch
    case NvimTerminalContextDiagnosticCode.instanceMissing.rawValue:
      .unavailableEndpoint
    default:
      .unavailableEndpoint
    }
  }

  private func nvimNavigationMatchesVisibleTmuxPane(
    paneID: PaneContentID,
    context: ActionContextSnapshot,
    nvimProvider: NvimTerminalContextProviderSnapshot
  ) -> Bool {
    let contextTmux = RuntimeLaunchBootstrap.resolvedTmuxContext(for: paneID, context: context)
    let hasTmuxIdentity = usableTmuxIdentityHintExists(for: paneID)
    let hasTmuxContext = contextTmux.map(RuntimeLaunchBootstrap.isRegisteredTmuxContext) ?? false
    guard hasTmuxContext || hasTmuxIdentity else {
      return true
    }
    if hasTmuxIdentity {
      let cachedProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
      if cachedProvider.status == .available,
        tmuxProviderCanDecideNvimVisibility(cachedProvider)
      {
        return nvimProviderMatchesVisibleTmux(nvimProvider, tmuxProvider: cachedProvider)
      }
      guard
        let refreshedProvider = refreshTmuxProviderForNavigation(
          paneID: paneID,
          paneKind: .terminal,
          previousProvider: cachedProvider,
          preferredClientTarget: cachedProvider.clientIdentity?.clientTarget,
          now: tmuxNow()
        )
      else {
        return false
      }
      return nvimProviderMatchesVisibleTmux(nvimProvider, tmuxProvider: refreshedProvider)
    }
    guard let contextTmux else {
      return true
    }
    return nvimProviderMatchesVisibleTmux(nvimProvider, tmuxProvider: contextTmux)
  }

  private func tmuxProviderCanDecideNvimVisibility(
    _ tmuxProvider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    tmuxProvider.navigationEffectiveActivePaneID != nil
      && tmuxProvider.activePaneCurrentCommand?.isEmpty == false
  }

  private func nvimProviderMatchesVisibleTmux(
    _ nvimProvider: NvimTerminalContextProviderSnapshot,
    tmuxProvider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    guard tmuxProvider.status == .available,
      let activeTmuxPaneID = tmuxProvider.navigationEffectiveActivePaneID,
      let nvimTmuxPaneID = nvimProvider.tmuxPaneID,
      !nvimTmuxPaneID.isEmpty,
      activeTmuxPaneID == nvimTmuxPaneID,
      let activeCommand = tmuxProvider.activePaneCurrentCommand,
      RuntimeLaunchBootstrap.isNvimCommand(activeCommand)
    else {
      return false
    }
    return true
  }

  private func dispatchTmuxSelection(
    actionID: ActionID,
    paneID: PaneContentID,
    targetID: String,
    context: ActionContextSnapshot,
    command: (TmuxTerminalContextProviderSnapshot) -> TmuxSelectionCommandResolution
  ) -> ActionDispatchResult {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    let workspaceID = context.workspace?.id
    let workspaceTabID = context.workspaceTab?.id
    guard paneKind(for: paneID, in: context) == .terminal else {
      let provider = terminalContextProviderStore.snapshot().tmuxProvider(for: paneID)
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: TmuxTerminalContextDiagnosticCode.unsupportedPaneKind.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, .unsupportedPaneKind))
    }

    let provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard provider.status == .available else {
      let code: TmuxTerminalContextDiagnosticCode =
        provider.status == .stale ? .staleContext : .invalidContext
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: code.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, code))
    }
    guard TmuxRuntimeServerSelector(provider: provider) != nil else {
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: TmuxTerminalContextDiagnosticCode.identityUnavailable.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, .identityUnavailable))
    }

    switch command(provider) {
    case .noOp:
      traceRecorder.recordSelectSucceeded(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: "tmux_target_already_active"
      )
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .failed(let code):
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: code.rawValue
      )
      return .failed(tmuxSelectionFailure(actionID, code))
    case .command(let argv):
      guard let executableURL = tmuxContextProvider.executableResolver() else {
        traceRecorder.recordSelectFailed(
          actionID: actionID,
          workspaceID: workspaceID,
          workspaceTabID: workspaceTabID,
          paneID: paneID,
          provider: provider,
          targetID: targetID,
          diagnosticCode: TmuxTerminalContextDiagnosticCode.missing.rawValue
        )
        return .failed(tmuxSelectionFailure(actionID, .missing))
      }
      let currentProvider = currentTmuxProvider(for: paneID, now: tmuxNow())
      guard
        currentPaneKind(for: paneID) == .terminal,
        usableTmuxIdentityHintExists(for: paneID),
        currentProvider.status == .available
      else {
        let code: TmuxTerminalContextDiagnosticCode =
          currentProvider.status == .stale ? .staleContext : .invalidContext
        traceRecorder.recordSelectFailed(
          actionID: actionID,
          workspaceID: workspaceID,
          workspaceTabID: workspaceTabID,
          paneID: paneID,
          provider: currentProvider,
          targetID: targetID,
          diagnosticCode: code.rawValue
        )
        return .failed(tmuxSelectionFailure(actionID, code))
      }
      guard let currentSelector = TmuxRuntimeServerSelector(provider: currentProvider) else {
        traceRecorder.recordSelectFailed(
          actionID: actionID,
          workspaceID: workspaceID,
          workspaceTabID: workspaceTabID,
          paneID: paneID,
          provider: currentProvider,
          targetID: targetID,
          diagnosticCode: TmuxTerminalContextDiagnosticCode.identityUnavailable.rawValue
        )
        return .failed(tmuxSelectionFailure(actionID, .identityUnavailable))
      }
      traceRecorder.recordSelectRequested(
        actionID: actionID,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: currentProvider,
        targetID: targetID
      )
      let runner = tmuxContextProvider.runner
      let tmuxRequest = TmuxCommandRequest(
        executableURL: executableURL,
        argv: currentSelector.argv + argv,
        timeout: tmuxContextProvider.timeout
      )
      let taskID = UUID()
      let task = Task(priority: .utility) { @MainActor [weak self] in
        let result = await runner.run(tmuxRequest)
        await self?.finishTmuxSelection(
          result,
          actionID: actionID,
          paneID: paneID,
          targetID: targetID,
          context: context,
          provider: currentProvider
        )
        self?.pendingTmuxSelectionTasks.removeValue(forKey: taskID)
      }
      pendingTmuxSelectionTasks[taskID] = task
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    }
  }

  private func currentTmuxProvider(
    for paneID: PaneContentID,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot {
    var provider = terminalContextProviderStore.snapshot().tmuxProvider(for: paneID)
    guard provider.status == .available else {
      return provider
    }
    guard provider.lastSeenAt != nil, let staleAfter = provider.staleAfter else {
      provider.status = .unavailable
      provider.unavailableReasons = [.providerUnavailable]
      return provider
    }
    guard now.timeIntervalSince1970 <= staleAfter else {
      provider.status = .stale
      provider.unavailableReasons = [.staleContext]
      return provider
    }
    return provider
  }

  private func finishTmuxSelection(
    _ result: TmuxCommandResult,
    actionID: ActionID,
    paneID: PaneContentID,
    targetID: String,
    context: ActionContextSnapshot,
    provider: TmuxTerminalContextProviderSnapshot
  ) async {
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    switch result {
    case .success:
      guard currentPaneKind(for: paneID) == .terminal, usableTmuxIdentityHintExists(for: paneID)
      else {
        return
      }
      traceRecorder.recordSelectSucceeded(
        actionID: actionID,
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        targetID: targetID
      )
      await refreshTmuxTerminalContext(
        for: paneID,
        paneKind: .terminal,
        now: tmuxNow(),
        preferredClientTarget: provider.clientIdentity?.clientTarget,
        normalizeActivePaneFromGeometry: true
      )
    case .failure(let error):
      let now = tmuxNow()
      traceRecorder.recordSelectFailed(
        actionID: actionID,
        workspaceID: context.workspace?.id,
        workspaceTabID: context.workspaceTab?.id,
        paneID: paneID,
        provider: provider,
        targetID: targetID,
        diagnosticCode: tmuxDiagnosticCode(from: error).rawValue
      )
      let currentContext = currentActionContext(focusedWindowID: context.focusedWindowID)
      guard paneKind(for: paneID, in: currentContext) == .terminal,
        isCurrentTmuxActionPane(paneID, in: currentContext),
        usableTmuxIdentityHintExists(for: paneID),
        currentTmuxProvider(for: paneID, now: now).status == .available
      else {
        return
      }
      commandPaletteController.open(context: currentContext)
    }
  }

  private func isCurrentTmuxActionPane(
    _ paneID: PaneContentID,
    in context: ActionContextSnapshot
  ) -> Bool {
    context.commandDeliveryTargetPane?.id == paneID || context.lastTerminalLikePane?.id == paneID
  }

  private func tmuxSelectionFailure(
    _ actionID: ActionID,
    _ code: TmuxTerminalContextDiagnosticCode
  ) -> ActionDispatchFailure {
    let message = tmuxSelectionFailureMessage(for: code)
    return ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .terminal,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: code.rawValue
      )
    )
  }

  private func tmuxSelectionFailureMessage(
    for code: TmuxTerminalContextDiagnosticCode
  ) -> String {
    switch code {
    case .missing:
      return "Tmux is not available."
    case .identityUnavailable:
      return "Tmux socket identity is unavailable."
    case .clientIdentityUnavailable:
      return "Tmux client identity is unavailable."
    case .targetMissing:
      return "Tmux target is unavailable."
    case .unsupportedPaneKind:
      return "Tmux actions require a local terminal pane."
    case .staleContext:
      return "Tmux action context is stale."
    case .invalidContext:
      return "Tmux action context is invalid."
    case .serverMissing:
      return "Tmux server is unavailable."
    case .timeout:
      return "Tmux command timed out."
    case .parseFailed, .commandFailed:
      return "Tmux command failed."
    }
  }

  private func tmuxDiagnosticCode(
    from error: TmuxCommandExecutionError
  ) -> TmuxTerminalContextDiagnosticCode {
    switch error {
    case .missingExecutable:
      return .missing
    case .serverMissing:
      return .serverMissing
    case .targetMissing:
      return .targetMissing
    case .timeout:
      return .timeout
    case .commandFailed:
      return .commandFailed
    }
  }

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    tmuxIdentityRegistry.removeIdentity(for: paneID)
    terminalContextProviderStore.removeRecordedProviders(for: paneID)
    terminalContextProviderDidMutate()
  }

  func removeTerminalContextProviders(for paneIDs: [PaneContentID]) {
    for paneID in paneIDs {
      removeTerminalContextProviders(for: paneID)
    }
  }

  func removeTerminalContextProviders(in tabID: WorkspaceTabID) {
    guard let store = tabStore(containing: tabID),
      let tab = store.tabs.first(where: { $0.id == tabID })
    else {
      return
    }
    for pane in tab.paneContents where pane.kind == .terminal {
      removeTerminalContextProviders(for: pane.id)
    }
  }

  func applicationWillTerminate() {
    localControlEndpoint?.stop()
    fileWatchRefreshCoordinator.stop()
    fileSearchRuntimeStore.stop()
    sessionPersistenceCoordinator?.flushForAppTermination()
  }

  func recordObservedSessionLayoutMutation(reason: String) {
    sessionPersistenceCoordinator?.recordObservedLayoutMutation(reason: reason)
    refreshActionContextProjection()
    localControlRuntimeIdentity.recordContextMutation(from: workspaceStore)
  }

  func recordObservedSessionFocusMutation(
    reason: String,
    previouslyFocusedPaneID: PaneContentID? = nil
  ) {
    sessionPersistenceCoordinator?.recordObservedFocusMutation(reason: reason)
    refreshActionContextProjection()
    localControlRuntimeIdentity.recordContextMutation(
      from: workspaceStore,
      additionalFocusedPaneID: previouslyFocusedPaneID
    )
  }

  private func terminalContextProviderDidMutate(recordingLocalControlMutation: Bool = true) {
    refreshActionContextProjection(refreshingCommandPaletteContext: true)
    if recordingLocalControlMutation {
      localControlRuntimeIdentity.recordContextMutation(from: workspaceStore)
    }
  }

  func refreshActionContextProjection(refreshingCommandPaletteContext: Bool = false) {
    workspaceProjectionInvalidationObserver?()
    scheduleFileTreeRuntimeReconcile()
    scheduleGitFocusedRepoRuntimeReconcile()
    if refreshingCommandPaletteContext {
      RuntimeLaunchBootstrap.refreshCommandPaletteResultsIfOpen(
        controller: commandPaletteController
      ) { focusedWindowID in
        currentActionContextSnapshot(focusedWindowID: focusedWindowID)
      }
    } else {
      commandPaletteController.refreshResultsIfOpen()
    }
  }

  func recordCurrentLocalControlFocusObservation() {
    localControlRuntimeIdentity.recordCurrentFocusObservation(from: workspaceStore)
  }

  private func recordTerminalContextTrace(in context: ActionContextSnapshot) {
    let recorder = TerminalContextTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    var recordedPaneIDs = Set<PaneContentID>()
    for resolvedContext in [
      context.commandDeliveryTargetPane?.resolvedTerminalContext,
      context.lastTerminalLikePane?.resolvedTerminalContext,
    ].compactMap({ $0 }) where recordedPaneIDs.insert(resolvedContext.paneContentID).inserted {
      recorder.record(resolvedContext)
    }
  }

  func reconcileFilePreviewRuntimes() async {
    _ = requestFilePreviewRuntimeReconcile(watchReconcile: .none)
    while let filePreviewReconcileTask {
      await filePreviewReconcileTask.value
    }
  }

  func scheduleFilePreviewRuntimeReconcile(previewWatchOnly: Bool = false) {
    _ = requestFilePreviewRuntimeReconcile(
      watchReconcile: previewWatchOnly ? .preview : .all)
  }

  private func requestFilePreviewRuntimeReconcile(
    watchReconcile: FilePreviewWatchReconcile
  ) -> Task<Void, Never> {
    needsFilePreviewReconcile = true
    if watchReconcile.rawValue > pendingFilePreviewWatchReconcile.rawValue {
      pendingFilePreviewWatchReconcile = watchReconcile
    }
    if let filePreviewReconcileTask {
      return filePreviewReconcileTask
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.drainFilePreviewRuntimeReconciles()
    }
    filePreviewReconcileTask = task
    return task
  }

  private func drainFilePreviewRuntimeReconciles() async {
    while needsFilePreviewReconcile {
      needsFilePreviewReconcile = false
      let watchReconcile = pendingFilePreviewWatchReconcile
      pendingFilePreviewWatchReconcile = .none
      await filePreviewRuntimeStore.reconcile(
        workspaces: workspaceStore.workspaces.map {
          FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
        }
      )
      switch watchReconcile {
      case .none:
        break
      case .preview:
        await reconcilePreviewFileWatchSubscription()
      case .all:
        await reconcileFileWatchSubscriptions()
      }
    }
    filePreviewReconcileTask = nil
  }

  func reconcileFileTreeRuntimes() async {
    _ = requestFileTreeRuntimeReconcile(reconcileFileWatch: false)
    while let fileTreeReconcileTask {
      await fileTreeReconcileTask.value
    }
  }

  func selectFileTreeEntry(_ entryID: FileTreeEntryID?, tabID: WorkspaceTabID? = nil) {
    let targetTabID = tabID ?? workspaceTabStore.selectedTabID
    fileTreeRuntimeStore.model(for: targetTabID)?.select(entryID)
  }

  func fileTreePanelPresentation(tabID: WorkspaceTabID? = nil) -> FileTreePanelPresentation {
    let targetTabID = tabID ?? workspaceTabStore.selectedTabID
    let treeState =
      fileTreeRuntimeStore.model(for: targetTabID)?.state
      ?? FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
    let searchSnapshot = fileSearchRuntimeStore.currentRootSnapshot(for: targetTabID).map {
      FileTreePanelSearchSnapshot(
        identity: FileTreePanelSearchIdentity(
          workspaceID: $0.root.workspaceID,
          workspaceTabID: $0.root.workspaceTabID,
          rootPath: $0.root.rootPath,
          sourcePaneContentID: $0.root.sourcePaneContentID,
          rootGeneration: $0.root.rootGeneration
        ),
        status: $0.status,
        query: $0.query,
        results: $0.results,
        hasAcceptedQueryPresentation: $0.hasAcceptedQueryPresentation,
        isSearching: $0.isSearching
      )
    }
    return makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: searchSnapshot,
      searchWorkIdentities: fileSearchRuntimeStore.activePresentationWorkIdentities(
        for: targetTabID)
    )
  }

  func fileTreePanelSearchSnapshot(tabID: WorkspaceTabID? = nil) -> FileTreePanelSearchSnapshot? {
    fileTreePanelPresentation(tabID: tabID).searchSnapshot
  }

  func updateFileTreePanelSearchQuery(
    _ query: FileSearchQuery,
    expectedIdentity: FileTreePanelSearchIdentity
  ) {
    guard
      !Task.isCancelled,
      expectedIdentity.workspaceTabID == workspaceTabStore.selectedTabID,
      fileTreePanelPresentation(tabID: expectedIdentity.workspaceTabID).searchSnapshot?.identity
        == expectedIdentity
    else {
      return
    }
    fileSearchRuntimeStore.searchCurrentRoot(
      tabID: expectedIdentity.workspaceTabID,
      query: query
    )
  }

  func scheduleFileTreeRuntimeReconcile() {
    _ = requestFileTreeRuntimeReconcile(reconcileFileWatch: true)
  }

  private func requestFileTreeRuntimeReconcile(
    reconcileFileWatch: Bool
  ) -> Task<Void, Never> {
    needsFileTreeReconcile = true
    needsFileTreeWatchReconcile = needsFileTreeWatchReconcile || reconcileFileWatch
    if let fileTreeReconcileTask {
      return fileTreeReconcileTask
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.drainFileTreeRuntimeReconciles()
    }
    fileTreeReconcileTask = task
    return task
  }

  private func drainFileTreeRuntimeReconciles() async {
    while needsFileTreeReconcile {
      needsFileTreeReconcile = false
      let reconcileFileWatch = needsFileTreeWatchReconcile
      needsFileTreeWatchReconcile = false
      let context = currentActionContextSnapshot()
      let liveTabIDs = Set(workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) })
      await fileTreeRuntimeStore.reconcileSelectedTab(
        context: context,
        liveTabIDs: liveTabIDs
      )
      await fileSearchRuntimeStore.reconcileSelectedTab(
        context: context,
        fileTreePanelState: (context.workspaceTab?.id).flatMap {
          fileTreeRuntimeStore.model(for: $0)?.state
        },
        liveTabIDs: liveTabIDs
      )
      if reconcileFileWatch {
        await reconcileFileWatchSubscriptions()
      }
    }
    fileTreeReconcileTask = nil
  }

  func reconcileGitFocusedRepoRuntime() async {
    await gitFocusedRepoRuntimeStore.reconcileSelectedTab(
      context: currentActionContextSnapshot(),
      liveTabIDs: Set(workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) })
    )
  }

  func scheduleGitFocusedRepoRuntimeReconcile() {
    Task { @MainActor in
      await reconcileGitFocusedRepoRuntime()
    }
  }

  func openChangesPaneFromFocusedGitContext(
    actionContext: ActionContextSnapshot,
    selectedFile: String? = nil
  ) -> GitActionResult {
    guard
      let workspaceTabID = actionContext.workspaceTab?.id,
      let resolvedContext = resolvedGitContext(for: workspaceTabID, matching: actionContext),
      let tabStore = tabStore(containing: workspaceTabID)
    else {
      recordChangesPaneCaptureUnavailable(actionContext: actionContext)
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }

    let changesContext = ChangesPaneContext(
      repoRoot: resolvedContext.repoRoot,
      repositoryID: resolvedContext.repositoryID,
      sourceWorkspaceID: resolvedContext.workspaceID,
      sourceWorkspaceTabID: resolvedContext.workspaceTabID,
      sourcePaneContentID: resolvedContext.sourcePaneContentID,
      selectedFile: selectedFile
    )
    switch createOrFocusChangesPane(
      context: changesContext,
      in: workspaceTabID,
      tabStore: tabStore
    ) {
    case .created(let paneID), .focusedExisting(let paneID):
      _ = focusPaneKeyboardOwner(
        paneID,
        tabID: workspaceTabID,
        context: actionContext,
        reason: .paneFocusAction
      )
      recordChangesPaneCaptureSucceeded(resolvedContext: resolvedContext)
      return .succeeded
    case .invalidContext:
      recordChangesPaneCaptureUnavailable(actionContext: actionContext)
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    case .tabNotFound:
      let unavailable = ActionUnavailable(
        reason: "The Git workspace tab is no longer available.",
        diagnosticCode: "git_workspace_tab_missing"
      )
      recordChangesPaneCaptureUnavailable(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        unavailable: unavailable
      )
      return .unavailable(unavailable)
    case .layoutRejected(let reason):
      let failure = ActionDispatchFailure(
        message: "Changes pane could not be opened.",
        diagnostic: ActionDispatchDiagnostic(
          actionID: "git.open_changes",
          domain: .git,
          severity: .error,
          recovery: .needsUserAction,
          message: "Changes pane could not be opened.",
          diagnosticCode: reason
        )
      )
      recordChangesPaneCaptureFailed(
        failure,
        actionContext: actionContext,
        resolvedContext: resolvedContext
      )
      return .failed(failure)
    }
  }

  private func createOrFocusChangesPane(
    context changesContext: ChangesPaneContext,
    in workspaceTabID: WorkspaceTabID,
    tabStore: WorkspaceTabStore
  ) -> WorkspaceTabChangesPaneCreateResult {
    guard let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: workspaceTabID) else {
      return tabStore.createOrFocusChangesPane(context: changesContext, in: workspaceTabID)
    }
    guard
      let tab = tabStore.tabs.first(where: { $0.id == workspaceTabID })
    else {
      return .tabNotFound(workspaceTabID)
    }

    if let existingPane = tab.paneContents.first(where: {
      $0.kind == .changes && $0.changesContext == changesContext
    }) {
      switch surface.performFocus(paneContentID: existingPane.id) {
      case .succeeded:
        return .focusedExisting(existingPane.id)
      case .unavailable("pane_not_found"):
        return appendExistingChangesPane(existingPane, through: surface)
      case .unavailable(let reason), .rejected(let reason):
        return .layoutRejected(reason)
      }
    }

    guard
      let paneContent = tabStore.reserveChangesPaneContent(
        context: changesContext,
        in: workspaceTabID
      )
    else {
      return .tabNotFound(workspaceTabID)
    }
    switch surface.performAppendPaneContent(paneContent) {
    case .succeeded:
      return .created(paneContent.id)
    case .unavailable(let reason), .rejected(let reason):
      return .layoutRejected(reason)
    }
  }

  private func appendExistingChangesPane(
    _ paneContent: PaneContentRecord,
    through surface: BonsplitWorkspaceTabSurface
  ) -> WorkspaceTabChangesPaneCreateResult {
    switch surface.performAppendPaneContent(paneContent) {
    case .succeeded:
      return .focusedExisting(paneContent.id)
    case .unavailable(let reason), .rejected(let reason):
      return .layoutRejected(reason)
    }
  }

  private func recordChangesPaneCaptureSucceeded(resolvedContext: GitFocusedRepoContext) {
    runtimeTraceRecorder.startSpan(
      name: "git.changes_pane.capture_succeeded",
      category: .action,
      attributes: changesPaneTraceAttributes(
        actionContext: nil,
        resolvedContext: resolvedContext,
        diagnosticCode: nil
      )
    ).finish(status: .succeeded)
  }

  fileprivate func recordChangesPaneCaptureUnavailable(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext? = nil,
    unavailable: ActionUnavailable = GitActionHandlers.missingResolvedRepo()
  ) {
    runtimeTraceRecorder.startSpan(
      name: "git.changes_pane.capture_unavailable",
      category: .action,
      attributes: changesPaneTraceAttributes(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        diagnosticCode: unavailable.diagnosticCode
      )
    ).finish(status: .failed)
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .git,
        eventType: "git.changes_pane.open.unavailable",
        severity: .warning,
        status: .blocked,
        summary: "Changes pane could not be opened.",
        message: unavailable.reason,
        actionID: "git.open_changes",
        diagnosticCode: unavailable.diagnosticCode,
        recovery: .needsUserAction,
        attentionState: .unread,
        context: changesPaneActivityContext(
          actionContext: actionContext,
          resolvedContext: resolvedContext
        ),
        metadata: changesPaneActivityMetadata(resolvedContext: resolvedContext)
      ))
  }

  private func recordChangesPaneCaptureFailed(
    _ failure: ActionDispatchFailure,
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext
  ) {
    let attributes = changesPaneTraceAttributes(
      actionContext: actionContext,
      resolvedContext: resolvedContext,
      diagnosticCode: failure.diagnostic.diagnosticCode
    )
    runtimeTraceRecorder.startSpan(
      name: "git.changes_pane.capture_failed",
      category: .action,
      attributes: attributes
    ).finish(status: .failed)
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .git,
        eventType: "git.changes_pane.open.failed",
        severity: .error,
        status: .failed,
        summary: failure.message,
        message: failure.diagnostic.message,
        actionID: "git.open_changes",
        diagnosticCode: failure.diagnostic.diagnosticCode,
        recovery: failure.diagnostic.recovery,
        attentionState: .unread,
        context: ActivityEventContext(
          workspaceID: resolvedContext.workspaceID,
          workspaceTabID: resolvedContext.workspaceTabID,
          paneID: resolvedContext.sourcePaneContentID,
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "repo_root": .string(boundedGitPath(resolvedContext.repoRoot)),
          "request_id": .string(resolvedContext.requestID.rawValue),
          "context_generation": .number(Double(resolvedContext.contextGeneration)),
        ]
      ))
  }

  private func changesPaneActivityContext(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext?
  ) -> ActivityEventContext {
    let pane = actionContext.lastTerminalLikePane
    return ActivityEventContext(
      workspaceID: resolvedContext?.workspaceID ?? actionContext.workspace?.id,
      workspaceTabID: resolvedContext?.workspaceTabID ?? actionContext.workspaceTab?.id,
      paneID: resolvedContext?.sourcePaneContentID ?? pane?.id,
      paneIndexAtCreation: pane?.sourcePaneIndex,
      paneTitle: pane?.sourcePaneTitle,
      cwd: resolvedContext.map { boundedGitPath($0.localCWD) }
        ?? pane?.resolvedTerminalContext?.localCWD.map(boundedGitPath),
      repoPath: resolvedContext.map { boundedGitPath($0.repoRoot) },
      remoteContext: pane?.remoteCWD.map(boundedRemotePath),
      scopeType: .panel,
      scopeID: PanelModeID.git.rawValue
    )
  }

  private func changesPaneActivityMetadata(
    resolvedContext: GitFocusedRepoContext?
  ) -> [String: ActivityMetadataValue] {
    guard let resolvedContext else {
      return [:]
    }
    return [
      "repo_root": .string(boundedGitPath(resolvedContext.repoRoot)),
      "request_id": .string(resolvedContext.requestID.rawValue),
      "context_generation": .number(Double(resolvedContext.contextGeneration)),
    ]
  }

  private func changesPaneTraceAttributes(
    actionContext: ActionContextSnapshot?,
    resolvedContext: GitFocusedRepoContext?,
    diagnosticCode: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "panel.mode": .string(PanelModeID.git.rawValue)
    ]
    if let workspaceID = resolvedContext?.workspaceID ?? actionContext?.workspace?.id {
      attributes["workspace.id"] = .string(workspaceID.rawValue)
    }
    if let workspaceTabID = resolvedContext?.workspaceTabID ?? actionContext?.workspaceTab?.id {
      attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
    }
    if let resolvedContext {
      attributes["pane.id"] = .string(resolvedContext.sourcePaneContentID.rawValue)
      attributes["cwd.path"] = .string(boundedGitPath(resolvedContext.localCWD))
      attributes["cwd.source"] = .string(resolvedContext.cwdSource.rawValue)
      if let providerGeneration = resolvedContext.terminalProviderGeneration {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
      attributes["repo.root"] = .string(boundedGitPath(resolvedContext.repoRoot))
      attributes["request.id"] = .string(resolvedContext.requestID.rawValue)
      attributes["context.generation"] = .number(Double(resolvedContext.contextGeneration))
    } else if let pane = actionContext?.lastTerminalLikePane {
      attributes["pane.id"] = .string(pane.id.rawValue)
      if let resolved = pane.resolvedTerminalContext {
        attributes["cwd.source"] = .string(resolved.cwdSource.rawValue)
        if let providerGeneration = resolved.providerGeneration {
          attributes["provider.generation"] = .number(Double(providerGeneration))
        }
        if let localCWD = resolved.localCWD {
          attributes["cwd.path"] = .string(boundedGitPath(localCWD))
        }
      }
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    return attributes
  }

  private func boundedGitPath(_ path: String) -> String {
    let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
    guard canonical.count > 160 else {
      return canonical
    }
    return "..." + canonical.suffix(157)
  }

  private func boundedRemotePath(_ path: String) -> String {
    guard path.count > 160 else {
      return path
    }
    return "..." + path.suffix(157)
  }

  func scheduleFileWatchSubscriptionReconcile() {
    Task { @MainActor in
      await reconcileFileWatchSubscriptions()
    }
  }

  func reconcileFileWatchSubscriptions() async {
    if isReconcilingFileWatchSubscriptions {
      needsFileWatchSubscriptionReconcile = true
      return
    }

    isReconcilingFileWatchSubscriptions = true
    defer {
      isReconcilingFileWatchSubscriptions = false
    }
    repeat {
      needsFileWatchSubscriptionReconcile = false
      await reconcileFileWatchSubscriptionsOnce()
    } while needsFileWatchSubscriptionReconcile
  }

  func reconcilePreviewFileWatchSubscription() async {
    if isReconcilingFileWatchSubscriptions {
      needsFileWatchSubscriptionReconcile = true
      return
    }

    isReconcilingFileWatchSubscriptions = true
    defer {
      isReconcilingFileWatchSubscriptions = false
    }
    needsFileWatchSubscriptionReconcile = false
    await reconcilePreviewFileWatchSubscriptionOnce()
    while needsFileWatchSubscriptionReconcile {
      needsFileWatchSubscriptionReconcile = false
      await reconcileFileWatchSubscriptionsOnce()
    }
  }

  private func reconcileFileWatchSubscriptionsOnce() async {
    let context = currentActionContextSnapshot()
    let treePanelStateTabID = context.workspaceTab?.id
    await fileWatchRefreshCoordinator.reconcile(
      contextProvider: { [weak self] in
        self?.currentActionContextSnapshot() ?? context
      },
      fileTreePanelStateProvider: { [weak self] in
        guard let treePanelStateTabID else {
          return nil
        }
        return self?.fileTreeRuntimeStore.model(for: treePanelStateTabID)?.state
      },
      previewCandidate: { [weak self] paneID in
        guard let self else {
          return nil
        }
        return self.fileWatchPreviewCandidate(
          for: paneID,
          context: self.currentActionContextSnapshot()
        )
      }
    )
  }

  private func reconcilePreviewFileWatchSubscriptionOnce() async {
    let context = currentActionContextSnapshot()
    await fileWatchRefreshCoordinator.reconcilePreview(
      contextProvider: { [weak self] in
        self?.currentActionContextSnapshot() ?? context
      },
      previewCandidate: { [weak self] paneID in
        guard let self else {
          return nil
        }
        return self.fileWatchPreviewCandidate(
          for: paneID,
          context: self.currentActionContextSnapshot()
        )
      }
    )
  }

  func drainFileWatchRefreshCoordinator() async {
    await fileWatchRefreshCoordinator.drain()
  }

  private func fileWatchPreviewCandidate(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> FileWatchRefreshCoordinator.PreviewCandidate? {
    guard
      let selectedTabID = context.workspaceTab?.id,
      let owner = paneOwner(for: paneID),
      owner.workspaceTabID == selectedTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == selectedTabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      pane.kind == .filePreview,
      let paneContext = pane.filePreviewContext,
      let model = filePreviewRuntimeStore.model(for: paneID),
      model.isClosed == false,
      model.context.location.matchesSameLocalFile(paneContext.location)
    else {
      return nil
    }

    let recoveryRootPath =
      model.context.location.rootPath
      ?? (model.context.location.path as NSString).deletingLastPathComponent
    guard !recoveryRootPath.isEmpty else {
      return nil
    }

    return FileWatchRefreshCoordinator.PreviewCandidate(
      workspaceID: owner.workspaceID,
      workspaceTabID: selectedTabID,
      paneID: paneID,
      context: model.context,
      recoveryRootPath: recoveryRootPath,
      isClosed: model.isClosed
    )
  }

  func reconcileBrowserRuntimes() {
    browserRuntimeStore.reconcile(livePaneContentIDs: liveBrowserPaneContentIDs())
  }

  func scheduleBrowserRuntimeReconcile() {
    Task { @MainActor in
      reconcileBrowserRuntimes()
    }
  }

  func releaseBrowserRuntime(for paneID: PaneContentID) {
    browserRuntimeStore.releaseHandle(for: paneID)
  }

  func filePreviewPaneContentRenderer() -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self else {
        return AnyView(
          FilePreviewPaneView(
            request: request,
            state: .idle,
            dispatch: { _ in
              .unavailable(
                ActionUnavailable(
                  reason: "File preview runtime is not available.",
                  diagnosticCode: "missing_file_preview_runtime"
                ))
            }
          ))
      }
      return AnyView(
        FilePreviewRuntimePaneBridge(
          request: request,
          runtimeStore: filePreviewRuntimeStore,
          dispatch: { actionRequest in
            let context = self.currentActionContext()
            let result = self.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
              actionRequest
            ) {
              RuntimeLaunchBootstrap.dispatchWithTrace(
                actionRequest,
                context: context,
                runtime: self.commandRoutingRuntime,
                source: "file_preview_pane"
              )
            }
            self.postDispatchObserver?(actionRequest, result)
            return result
          }
        ))
    }
  }

  func browserPaneContentRenderer() -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self else {
        return AnyView(
          BrowserRuntimePaneBridge(
            request: request,
            runtimeHandle: nil,
            navigate: { _ in }
          ))
      }
      let context = request.paneContent.browserContext ?? BrowserPaneContext()
      let result = browserRuntimeStore.prepareHandle(
        BrowserRuntimeRequest(paneContentID: request.paneContentID, context: context)
      )
      if result.failure != nil {
        Task { @MainActor in
          self.recordBrowserRuntimeFailure(
            for: request.paneContentID,
            context: context,
            code: "browser_profile_unavailable",
            message: "Browser profile is unavailable."
          )
        }
      }
      return AnyView(
        BrowserRuntimePaneBridge(
          request: request,
          runtimeHandle: result.handle,
          navigate: { [weak self] navigation in
            self?.navigateBrowserPane(request.paneContentID, navigation: navigation)
          },
          claimPaneFocus: { [weak self] in
            guard let self else {
              return
            }
            _ = self.focusPaneKeyboardOwner(
              request.paneContentID,
              context: self.currentActionContext(),
              reason: .paneFocusAction
            )
          },
          attemptPendingFocus: { [weak self] in
            self?.attemptPendingBrowserWebViewFocus(for: request.paneContentID)
          }
        ))
    }
  }

  func navigateBrowserPane(
    _ paneContentID: PaneContentID,
    navigation: BrowserPaneNavigationRequest
  ) {
    browserOpenURLRuntimeActions().navigate(navigation, paneContentID: paneContentID)
  }

  private func browserOpenURLRuntimeActions() -> BrowserOpenURLRuntimeActions {
    BrowserOpenURLRuntimeActions(
      workspaceStore: workspaceStore,
      surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:),
      runtimeStore: browserRuntimeStore,
      externalOpener: browserExternalURLOpener.open,
      focusPane: { [weak self] paneID, tabID, context in
        guard let self else {
          return
        }
        _ = focusPaneKeyboardOwner(
          paneID,
          tabID: tabID,
          context: context,
          reason: .paneFocusAction
        )
      },
      scheduleReconcile: { [weak self] in
        self?.scheduleBrowserRuntimeReconcile()
      },
      scheduleSessionPersistence: { [weak self] reason in
        self?.sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: reason)
      }
    )
  }

  private func liveBrowserPaneContentIDs() -> Set<PaneContentID> {
    Self.liveBrowserPaneContentIDs(in: workspaceStore)
  }

  private static func liveBrowserPaneContentIDs(in workspaceStore: WorkspaceStore)
    -> Set<PaneContentID>
  {
    Set(
      workspaceStore.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            pane.kind == .browser ? pane.id : nil
          }
        }
      }
    )
  }

  private func recordBrowserRuntimeFailure(
    for paneID: PaneContentID,
    context: BrowserPaneContext,
    code: String,
    message: String
  ) {
    guard
      let owner = paneOwner(for: paneID),
      let tabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind == .browser })
    else {
      return
    }
    var failedContext = context
    failedContext.lastError = BrowserPaneError(code: code, message: message)
    var updatedPane = pane
    updatedPane.browserContext = failedContext
    guard case .replaced = owner.tabStore.replacePaneContent(paneID, with: updatedPane, in: tabID)
    else {
      return
    }
    bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?.updatePaneContent(updatedPane)
    sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "browser.runtime_failure")
  }

  func refreshSnippets() {
    snippetLoadGeneration += 1
    do {
      snippets = try snippetStore.listSnippets()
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
    scheduleSnippetsLoad()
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

  @discardableResult
  func createWorkspace(name: String? = nil) -> WorkspaceStoreCreateResult {
    let result = workspaceStore.createWorkspace(name: name)
    activateSelectedWorkspace()
    return result
  }

  @discardableResult
  func selectWorkspace(_ id: WorkspaceID) -> WorkspaceStoreSelectResult {
    let result = workspaceStore.selectWorkspace(id)
    if case .selected = result {
      activateSelectedWorkspace()
    }
    return result
  }

  @discardableResult
  func renameWorkspace(_ id: WorkspaceID, name: String) -> WorkspaceStoreRenameResult {
    let result = workspaceStore.renameWorkspace(id, name: name)
    if case .renamed = result {
      workspaceProjectionInvalidationObserver?()
    }
    return result
  }

  @discardableResult
  func deleteWorkspace(
    _ id: WorkspaceID,
    confirmation: ActionDispatchConfirmation = .none
  ) -> WorkspaceDeletionRuntimeResult {
    switch workspaceStore.deletionPlan(for: id) {
    case .protectedDefault(let workspaceID):
      workspaceDeletionConfirmedPrompts[workspaceID] = nil
      workspaceDeletionPendingPrompts[workspaceID] = nil
      return .protectedDefault(workspaceID)
    case .notFound(let workspaceID):
      workspaceDeletionConfirmedPrompts[workspaceID] = nil
      workspaceDeletionPendingPrompts[workspaceID] = nil
      return .notFound(workspaceID)
    case .planned(let plan):
      if case .none = confirmation {
        workspaceDeletionConfirmedPrompts[plan.workspaceID] = nil
        workspaceDeletionPendingPrompts[plan.workspaceID] = nil
      }
      var confirmedPrompts = workspaceDeletionConfirmedPrompts[plan.workspaceID] ?? [:]
      var pendingPrompts = workspaceDeletionPendingPrompts[plan.workspaceID] ?? [:]
      if case .confirmed(let confirmationID) = confirmation,
        let confirmedPaneID = pendingPrompts.first(where: { $0.value == confirmationID })?.key
      {
        confirmedPrompts[confirmedPaneID] = confirmationID
        pendingPrompts[confirmedPaneID] = nil
      }
      let terminalPaneIDs = terminalPaneIDs(in: plan)
      let closeRequests = terminalPaneIDs.map { paneID in
        (
          paneID,
          terminalCloseReason(
            for: confirmation,
            paneID: paneID,
            confirmedPrompts: confirmedPrompts,
            pendingPrompts: pendingPrompts
          )
        )
      }
      let orderedCloseRequests =
        closeRequests.filter { !$0.1.isUserConfirmed }
        + closeRequests.filter { $0.1.isUserConfirmed }
      var closedPaneIDs: [PaneContentID] = []
      for (paneID, closeReason) in orderedCloseRequests {
        switch terminalRuntimeRegistry.close(paneID, reason: closeReason) {
        case .closed:
          closedPaneIDs.append(paneID)
          if case .userConfirmed(let confirmationID) = closeReason {
            confirmedPrompts[paneID] = confirmationID
            pendingPrompts[paneID] = nil
          }
        case .notRunning:
          confirmedPrompts[paneID] = nil
          pendingPrompts[paneID] = nil
        case .requiresConfirmation(let prompt):
          workspaceDeletionConfirmedPrompts[plan.workspaceID] = confirmedPrompts
          pendingPrompts[paneID] = prompt.id
          workspaceDeletionPendingPrompts[plan.workspaceID] = pendingPrompts
          cancelClosedTerminals(closedPaneIDs)
          workspaceStore.recordDeleteBlocked(
            for: plan.workspaceID,
            diagnosticCode: "terminal_close_requires_confirmation"
          )
          return .requiresConfirmation(prompt)
        case .failed(let failure):
          workspaceDeletionConfirmedPrompts[plan.workspaceID] = nil
          workspaceDeletionPendingPrompts[plan.workspaceID] = nil
          cancelClosedTerminals(closedPaneIDs)
          workspaceStore.recordDeleteBlocked(
            for: plan.workspaceID,
            diagnosticCode: "terminal_close_failed"
          )
          return .failed(failure)
        }
      }

      for paneID in terminalPaneIDs {
        terminalRuntimeRegistry.destroy(paneID)
        removeTerminalContextProviders(for: paneID)
      }
      workspaceStore.workspaces
        .first { $0.id == plan.workspaceID }?
        .tabStore
        .closeTabsForWorkspaceDeletion()

      workspaceDeletionConfirmedPrompts[plan.workspaceID] = nil
      workspaceDeletionPendingPrompts[plan.workspaceID] = nil

      switch workspaceStore.commitDeletion(plan) {
      case .deleted(let workspaceID, let selectedWorkspaceID):
        activateSelectedWorkspace()
        scheduleFilePreviewRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        scheduleGitFocusedRepoRuntimeReconcile()
        scheduleBrowserRuntimeReconcile()
        return .deleted(workspaceID, selectedWorkspaceID: selectedWorkspaceID)
      case .protectedDefault(let workspaceID):
        return .protectedDefault(workspaceID)
      case .notFound(let workspaceID):
        return .notFound(workspaceID)
      case .stalePlan(let workspaceID):
        return .stalePlan(workspaceID)
      case .cleanupIncomplete(let workspaceID):
        return .stalePlan(workspaceID)
      }
    }
  }

  func terminalProcessDidExit(
    _ paneContentID: PaneContentID,
    status: TerminalProcessExitStatus
  ) {
    terminalProcessDidExit(paneContentID, report: .statusOnly(status))
  }

  func terminalProcessDidExit(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport
  ) {
    terminalExitRouter.handleExit(paneContentID: paneContentID, report: report)
  }

  private func terminalPaneIDs(in plan: WorkspaceDeletionPlan) -> [PaneContentID] {
    guard
      let workspace = workspaceStore.workspaces.first(where: { $0.id == plan.workspaceID })
    else {
      return []
    }
    let plannedPaneIDs = Set(plan.paneContentIDs)
    return workspace.tabStore.tabs
      .flatMap(\.paneContents)
      .filter { plannedPaneIDs.contains($0.id) && $0.kind.isTerminalLike }
      .map(\.id)
  }

  private func cancelClosedTerminals(_ paneIDs: [PaneContentID]) {
    for paneID in paneIDs {
      terminalRuntimeRegistry.cancelClose(paneID)
    }
  }

  private func terminalCloseReason(
    for confirmation: ActionDispatchConfirmation,
    paneID: PaneContentID,
    confirmedPrompts: [PaneContentID: ActionConfirmationID],
    pendingPrompts: [PaneContentID: ActionConfirmationID]
  ) -> TerminalCloseReason {
    if let confirmedPrompt = confirmedPrompts[paneID] {
      return .userConfirmed(confirmedPrompt)
    }
    switch confirmation {
    case .none:
      return .userRequested
    case .confirmed(let confirmationID) where pendingPrompts[paneID] == confirmationID:
      return .userConfirmed(confirmationID)
    case .confirmed:
      return .userRequested
    }
  }

  private func activateSelectedWorkspace() {
    let selectedStore = workspaceStore.selectedTabStore
    terminalRuntimeBootstrap.prepareExistingTerminals(
      in: selectedStore,
      launchMode: .freshRuntime
    )
    bonsplitWorkspaceTabSurfaceRegistry.transitionSelection(
      to: selectedStore.selectedTabID,
      activeTabIDs: Set(selectedStore.tabs.map(\.id))
    )
    workspaceProjectionInvalidationObserver?()
    scheduleFilePreviewRuntimeReconcile()
    scheduleFileTreeRuntimeReconcile()
    scheduleGitFocusedRepoRuntimeReconcile()
  }
}

@MainActor
final class PendingBrowserWebViewFocusRequests {
  private var paneIDs = Set<PaneContentID>()

  func contains(_ paneID: PaneContentID) -> Bool {
    paneIDs.contains(paneID)
  }

  func insert(_ paneID: PaneContentID) {
    paneIDs.insert(paneID)
  }

  func remove(_ paneID: PaneContentID) {
    paneIDs.remove(paneID)
  }
}

@MainActor
protocol BrowserFocusRetryScheduling {
  func schedule(_ action: @escaping @MainActor () -> Void)
}

@MainActor
struct BrowserFocusDispatchRetryScheduler: BrowserFocusRetryScheduling {
  func schedule(_ action: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        action()
      }
    }
  }
}

@MainActor
private func browserRuntimeFocusWouldStealBrowserAddressTextInput() -> Bool {
  if let event = NSApp.currentEvent, browserFocusMouseDownEvent(event),
    isBrowserAddressTextInput(browserFocusEventHitView(event))
  {
    return true
  }
  if let responder = NSApp.currentEvent?.window?.firstResponder,
    isBrowserAddressTextInput(responder)
  {
    return true
  }
  return isBrowserAddressTextInput(NSApp.keyWindow?.firstResponder)
}

@MainActor
private func browserFocusEventHitView(_ event: NSEvent) -> NSView? {
  guard let window = event.window, let contentView = window.contentView else {
    return nil
  }
  let point = contentView.convert(event.locationInWindow, from: nil)
  return contentView.hitTest(point)
}

private func browserFocusMouseDownEvent(_ event: NSEvent) -> Bool {
  switch event.type {
  case .leftMouseDown, .rightMouseDown, .otherMouseDown:
    return true
  default:
    return false
  }
}

@MainActor
private func isBrowserAddressTextInput(_ responder: NSResponder?) -> Bool {
  guard let responder else {
    return false
  }
  if responder is BrowserAddressTextInputResponder {
    return true
  }
  if let responderView = responder as? NSView {
    var ancestor = responderView.superview
    while let view = ancestor {
      if view is BrowserAddressTextInputResponder {
        return true
      }
      ancestor = view.superview
    }
  }
  guard
    let fieldEditor = responder as? NSTextView,
    fieldEditor.isFieldEditor
  else {
    return false
  }
  return fieldEditor.delegate is BrowserAddressTextInputResponder
}

@MainActor
private struct WorkspaceStoreLaunchState {
  let workspaceStore: WorkspaceStore
  let initialTerminalLaunchMode: ExistingTerminalLaunchMode
  let didApplyRestoredState: Bool
}

private struct SessionRestoreApplyFailure: LocalizedError {
  let reason: String

  var errorDescription: String? {
    reason
  }
}

private struct StartupRestoreApplicationState {
  let appliesRestore: Bool
  let preservesSavedRows: Bool
}

extension TerminalCloseReason {
  fileprivate var isUserConfirmed: Bool {
    if case .userConfirmed = self {
      return true
    }
    return false
  }
}

@MainActor
enum RuntimeLaunchBootstrap {
  static func runtime(
    configuration: ConfigurationBootstrapResult?,
    database: AppDatabase,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    copyToPasteboard: @escaping @Sendable (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    },
    pasteboardCopyResult: @escaping @Sendable (String) -> Bool = { text in
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(text, forType: .string)
    },
    openSnippetEditor: @escaping @MainActor @Sendable (Snippet) -> Void = { _ in },
    openSnippetCreateEditor: @escaping @MainActor @Sendable () -> Void = {},
    openSSHPicker: @escaping @MainActor @Sendable () -> Void = {},
    importOpenSSHConfig:
      @escaping @MainActor @Sendable (ActionContextSnapshot) ->
      ActionDispatchResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH import runtime is not available.",
            diagnosticCode: "missing_ssh_import_runtime"))
      },
    shellActions: ShellActionHandlers? = nil,
    postDispatchObserver: ActionPostDispatchObserver? = nil,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    restorePlan: SessionRestorePlan? = nil,
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    },
    sessionPersistenceScheduler: SessionPersistenceScheduling =
      SessionPersistenceDispatchScheduler(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    usageScores: (@Sendable () throws -> [ActionID: Int])? = nil,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator = .uuid(),
    defaultTerminalCWD: String = TerminalDefaultCWDResolver().defaultLocalCWD(),
    terminalRuntimeAdapterFactory: @escaping TerminalRuntimeAdapterFactory = { _, _, _ in
      if AppDiagnosticsBootstrap.isRunningUnderXCTest(
        environment: ProcessInfo.processInfo.environment
      ) {
        return HeadlessTerminalRuntimeAdapter()
      }
      return GhosttyTerminalRuntimeAdapter()
    },
    terminalMetadataScheduler: TerminalMetadataScheduling = TerminalMetadataDispatchScheduler(),
    terminalMetadataProjectionInvalidationObserver: (@MainActor () -> Void)? = nil,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)? = nil,
    terminalMetadataVisiblePaneSync:
      (@MainActor (WorkspaceTabID, PaneContentRecord) -> Void)? = nil,
    restoreApplicationCoordinatorHook: (@MainActor (SessionPersistenceCoordinator) -> Void)? = nil,
    workspaceIDGenerator: WorkspaceIDGenerator = .uuid(),
    localFilePreviewChooser: @escaping LocalFilePreviewChooser = defaultLocalFilePreviewChooser,
    localFilePreviewLoader: LocalFilePreviewRuntimeLoader? = nil,
    localFileTreeLoader: LocalFileTreeRuntimeLoader? = nil,
    fileSearchRuntimeSearcher: FileSearchRuntimeCachedSearcher? = nil,
    gitFocusedRepoResolver: GitFocusedRepoRuntimeResolver? = nil,
    gitRepositoryCacheLookup: GitFocusedRepoRuntimeCacheLookup? = nil,
    gitRepositoryRefresh: GitFocusedRepoRuntimeRefresher? = nil,
    gitStageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    gitUnstageFile: GitFocusedRepoRuntimeFileMutation? = nil,
    gitStageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
    gitUnstageAll: GitFocusedRepoRuntimeBulkMutation? = nil,
    gitCommit: GitFocusedRepoRuntimeCommitMutation? = nil,
    localFileWatchStarter: LocalFileWatchStarter? = nil,
    snippetLoader: SnippetRuntimeLoader? = nil,
    fileTreeRevealInFinder: @escaping @MainActor @Sendable (URL) -> Bool = { url in
      NSWorkspace.shared.activateFileViewerSelecting([url])
      return true
    },
    fileTreeOpenExternally: @escaping @MainActor @Sendable (URL) -> Bool = { url in
      NSWorkspace.shared.open(url)
    },
    browserWebViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    browserRuntimeFocusSuppressionOverride: (@MainActor () -> Bool)? = nil,
    browserFocusRetryScheduler: any BrowserFocusRetryScheduling =
      BrowserFocusDispatchRetryScheduler(),
    nvimRPCClient: any NvimRPCClient = NvimUnixRPCClient(),
    tmuxCommandRunner: any TmuxCommandRunning = TmuxProcessCommandRunner(),
    tmuxNow: @escaping @MainActor @Sendable () -> Date = { Date() },
    tmuxNavigationWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool = {
      semaphore, timeout in
      semaphore.wait(timeout: .now() + timeout) == .success
    },
    localPortScanner: any LocalPortScanning = LocalPortScanner(),
    localControlEndpointFactory: @escaping LocalControlEndpointFactory =
      defaultLocalControlEndpointFactory
  ) throws -> IbudoRuntime {
    let runtimeTraceRecorder = runtimeTraceRecorder ?? defaultRuntimeTraceRecorder()
    let localPortDiscoveryStore = LocalPortDiscoveryStore(
      scanner: localPortScanner,
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: runtimeTraceRecorder),
      diagnostics: LocalPortDiagnostics(traceRecorder: runtimeTraceRecorder)
    )
    let tmuxContextProvider = TmuxContextProvider(runner: tmuxCommandRunner)
    let runtimeSpan = runtimeTraceRecorder.startSpan(name: "startup.runtime", category: .startup)

    do {
      let usageStore = CommandUsageStore(database: database)
      let snippetStore = SnippetStore(database: database)
      let effectiveSnippetLoader = snippetLoader ?? defaultSnippetLoader(from: snippetStore)
      let initialSnippetState: (snippets: [Snippet], loadState: SnippetsPanelLoadState) = (
        [], .loading
      )
      let activityEventStore = activityEventStore ?? ActivityEventStore(database: database)
      let usageScoreCache = usageScoreCache(
        usageStore: usageStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        usageScores: usageScores
      )
      let controllerBox = CommandPaletteControllerBox()
      let runtimeBox = IbudoRuntimeBox()
      let sessionPersistenceCoordinatorBox = SessionPersistenceCoordinatorBox()
      let shellActions =
        shellActions
        ?? defaultShellActions(
          controllerBox: controllerBox,
          runtimeTraceRecorder: runtimeTraceRecorder,
          copyToPasteboard: copyToPasteboard,
          needsCwdSensitiveContextPreflight: { context in
            runtimeBox.runtime?.needsCwdSensitiveActionPreflight(for: context) ?? false
          },
          cwdSensitiveContext: { context in
            guard let runtime = runtimeBox.runtime else {
              return context
            }
            return await runtime.contextForCwdSensitiveAction(from: context)
          },
          cwdSensitiveWorkStarted: {
            runtimeBox.runtime?.beginCwdSensitiveTmuxWork()
          },
          cwdSensitiveWorkFinished: {
            runtimeBox.runtime?.finishCwdSensitiveTmuxWork()
          }
        )

      let workspaceTabLifecycleRecorder = WorkspaceTabTraceRecorder(
        runtimeTraceRecorder: runtimeTraceRecorder
      )
      let startupRestoreApplication = startupRestoreApplicationState(for: restorePlan)
      var workspaceStore: WorkspaceStore?
      func resolvedWorkspaceStore() -> WorkspaceStore {
        guard let workspaceStore else {
          preconditionFailure("Workspace store is not initialized.")
        }
        return workspaceStore
      }
      let terminalRuntimeRegistry = TerminalRuntimeBootstrap.registry(
        configuration: configuration,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        adapterFactory: terminalRuntimeAdapterFactory
      )
      let inputKeyDeliveryService = InputKeyDeliveryService(
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
      let localControlRuntimeIdentity = LocalControlRuntimeIdentity()
      let localControlEndpointEnvironmentReference = LocalControlEndpointEnvironmentReference()
      let tmuxIdentityRegistry = TmuxIdentityRegistry()
      let terminalLaunchCWDResolver = TerminalLaunchCWDResolver(
        defaultTerminalCWD: defaultTerminalCWD,
        warningRecorder: { warning in
          recordTerminalCWDWarning(warning, runtimeTraceRecorder: runtimeTraceRecorder)
        }
      )
      let terminalRuntimeBootstrap = TerminalRuntimeBootstrap(
        registry: terminalRuntimeRegistry,
        defaultTerminalCWD: defaultTerminalCWD,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        cwdResolver: terminalLaunchCWDResolver,
        configuration: configuration,
        configResolver: TerminalConfigRuntimeBridge().resolve,
        localControlEnvironmentProvider: { workspaceTabID, _ in
          guard
            let endpoint = localControlEndpointEnvironmentReference.endpoint,
            let owner = resolvedWorkspaceStore().workspace(containingTabID: workspaceTabID)
          else {
            return nil
          }
          return TerminalLocalControlEnvironmentContext(
            socketPath: endpoint.socketPath,
            appBootID: localControlRuntimeIdentity.appBootID,
            workspaceID: owner.workspaceID
          )
        }
      )
      var sessionPersistenceCoordinator: SessionPersistenceCoordinator?
      let bonsplitWorkspaceTabSurfaceRegistry = BonsplitWorkspaceTabSurfaceRegistry()
      let terminalConfigReloadCoordinator = TerminalConfigReloadCoordinator(
        storeProvider: {
          resolvedWorkspaceStore().selectedTabStore
        },
        allStoreProvider: {
          resolvedWorkspaceStore().workspaces.map(\.tabStore)
        },
        registry: terminalRuntimeRegistry,
        activityEventStore: activityEventStore
      )
      let terminalConfigActions = TerminalConfigActionHandlers.reloadBacked(
        terminalConfigReloadCoordinator,
        configuration: configuration
      )
      let filePreviewContextUpdateHandler: @MainActor (FilePreviewRuntimeContextUpdate) -> Void = {
        update in
        guard
          let owner = resolvedWorkspaceStore().workspace(containingPaneContentID: update.paneID),
          owner.workspaceID == update.workspaceID,
          owner.workspaceTabID == update.tabID,
          let tab = owner.tabStore.tabs.first(where: { $0.id == update.tabID }),
          let pane = tab.paneContents.first(where: { $0.id == update.paneID }),
          pane.kind == .filePreview,
          pane.filePreviewContext?.location.matchesSameLocalFile(update.context.location) == true
        else {
          return
        }

        var updatedPane = pane
        updatedPane.filePreviewContext = update.context
        guard
          case .replaced = owner.tabStore.replacePaneContent(
            pane.id,
            with: updatedPane,
            in: tab.id
          )
        else {
          return
        }
        sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "file_preview.metadata")
        runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
      }
      let filePreviewRuntimeStore =
        localFilePreviewLoader.map {
          FilePreviewRuntimeStore(
            loader: $0,
            traceRecorder: runtimeTraceRecorder,
            contextUpdateHandler: filePreviewContextUpdateHandler
          )
        }
        ?? FilePreviewRuntimeStore(
          service: LocalFilePreviewService(),
          traceRecorder: runtimeTraceRecorder,
          contextUpdateHandler: filePreviewContextUpdateHandler
        )
      let recordFileTreeListingFailure: FileTreeRuntimeListingFailureObserver = { result in
        let workspaceTabID = WorkspaceTabID(result.diagnostics.workspaceTabID)
        let workspaceStore = resolvedWorkspaceStore()
        guard
          workspaceStore.selectedTabStore.selectedTabID == workspaceTabID,
          let selectedTab = workspaceStore.selectedTabStore.selectedTab,
          selectedTab.sidebarState.isVisible,
          selectedTab.sidebarState.activeMode == .files
        else {
          return
        }
        let eventType: String
        let summary: String
        let diagnosticCode: String
        switch result.state {
        case .failed(let reason, _):
          eventType = "file_tree.listing.failed"
          summary = "Files listing failed."
          diagnosticCode = reason.rawValue
        case .unavailable(let reason):
          eventType = "file_tree.listing.unavailable"
          summary = "Files listing is unavailable."
          diagnosticCode = reason.rawValue
        case .idle, .loading, .loaded:
          return
        }
        _ = try? activityEventStore.append(
          ActivityEventDraft(
            category: .fileTree,
            eventType: eventType,
            severity: .error,
            status: .failed,
            summary: summary,
            message: summary,
            diagnosticCode: diagnosticCode,
            recovery: .retryable,
            attentionState: .unread,
            context: ActivityEventContext(
              workspaceID: WorkspaceID(result.diagnostics.workspaceID),
              workspaceTabID: workspaceTabID,
              paneID: PaneContentID(result.diagnostics.sourcePaneContentID),
              scopeType: .panel,
              scopeID: PanelModeID.files.rawValue
            ),
            metadata: [
              "root_path": .string(result.diagnostics.rootPath),
              "directory_path": .string(result.diagnostics.directoryPath),
              "request_id": .string(result.diagnostics.requestID),
              "context_generation": .number(Double(result.diagnostics.contextGeneration)),
            ]
          ))
      }
      let fileTreeRuntimeStore =
        localFileTreeLoader.map {
          FileTreeRuntimeStore(
            loader: $0,
            traceRecorder: runtimeTraceRecorder,
            listingFailureObserver: recordFileTreeListingFailure
          )
        }
        ?? FileTreeRuntimeStore(
          service: LocalFileTreeService(),
          traceRecorder: runtimeTraceRecorder,
          listingFailureObserver: recordFileTreeListingFailure
        )
      let gitRepositoryStore = GitRepositoryStore(
        traceRecorder: AsyncServiceTraceRecorder(traceRecorder: runtimeTraceRecorder)
      )
      let gitOperationQueue = GitOperationQueue(repositoryStore: gitRepositoryStore)
      let gitRepositoryRefreshService = GitRepositoryRefreshService(
        repositoryStore: gitRepositoryStore
      )
      let gitRepositoryMutationService = GitRepositoryMutationService(
        operationQueue: gitOperationQueue
      )
      let gitFocusedRepoRuntimeStore = GitFocusedRepoRuntimeStore(
        resolver: gitFocusedRepoResolver
          ?? { path, requestID in
            await GitRepositoryResolver().resolve(path: path, requestID: requestID)
          },
        cacheLookup: gitRepositoryCacheLookup
          ?? { repoRoot in
            await gitRepositoryStore.model(for: repoRoot)
          },
        refresher: gitRepositoryRefresh
          ?? { request in
            await gitRepositoryRefreshService.refresh(
              repoRoot: request.repoRoot,
              slices: request.slices,
              operationID: request.operationID,
              workspaceID: request.workspaceID,
              workspaceTabID: request.workspaceTabID,
              paneContentID: request.sourcePaneContentID,
              panelMode: request.panelMode.rawValue,
              diffSource: request.diffSource
            )
          },
        stageFile: gitStageFile
          ?? { request in
            try await gitRepositoryMutationService.stageFile(
              repoRoot: request.repoRoot,
              file: request.file,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        unstageFile: gitUnstageFile
          ?? { request in
            try await gitRepositoryMutationService.unstageFile(
              repoRoot: request.repoRoot,
              file: request.file,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        stageAll: gitStageAll
          ?? { request in
            try await gitRepositoryMutationService.stageAll(
              repoRoot: request.repoRoot,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        unstageAll: gitUnstageAll
          ?? { request in
            try await gitRepositoryMutationService.unstageAll(
              repoRoot: request.repoRoot,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        commit: gitCommit
          ?? { request in
            try await gitRepositoryMutationService.commit(
              repoRoot: request.repoRoot,
              message: request.message,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        traceRecorder: runtimeTraceRecorder,
        recordActivity: { draft in
          _ = try? activityEventStore.append(draft)
        }
      )
      let fileSearchIndexStore = FileSearchIndexStore(
        database: database,
        recordReadMeasurement: { measurement in
          let totalDurationMilliseconds =
            measurement.queryDurationMilliseconds
            + measurement.materializationDurationMilliseconds
          let span = runtimeTraceRecorder.startSpan(
            name: "file.search.snapshot.records_read",
            category: .storage,
            attributes: [
              "workspace_id": .string(measurement.root.workspaceID.rawValue),
              "workspace_tab_id": .string(measurement.root.workspaceTabID.rawValue),
              "source_pane_content_id": .string(measurement.root.sourcePaneContentID.rawValue),
              "root_generation": .number(Double(measurement.root.rootGeneration.rawValue)),
              "index_generation": .number(Double(measurement.root.indexGeneration.rawValue)),
              "content_revision": .number(Double(measurement.root.contentRevision.rawValue)),
              "root_path": .string(FileSearchDiagnostics.displayPath(measurement.root.rootPath)),
            ],
            startedAt: Date().addingTimeInterval(-totalDurationMilliseconds / 1_000)
          )
          span.finish(
            attributes: [
              "row_count": .number(Double(measurement.rowCount)),
              "query_duration_ms": .number(measurement.queryDurationMilliseconds),
              "materialization_duration_ms": .number(
                measurement.materializationDurationMilliseconds
              ),
            ]
          )
        }
      )
      let fileSearchRuntimeStore = FileSearchRuntimeStore(
        indexStore: fileSearchIndexStore,
        searchRecords: fileSearchRuntimeSearcher,
        recordActivity: { draft in
          _ = try? activityEventStore.append(draft)
        },
        traceRecorder: runtimeTraceRecorder
      )
      let localFileWatchStarter =
        localFileWatchStarter ?? { scope in
          await LocalFileWatchService().startWatching(scope)
        }
      let fileWatchRefreshCoordinator = FileWatchRefreshCoordinator(
        startWatching: localFileWatchStarter,
        treeRefresh: { [fileTreeRuntimeStore] tabID, path in
          guard let model = fileTreeRuntimeStore.model(for: tabID) else {
            return false
          }
          return await model.refreshForFileWatch(path: path)
        },
        previewRefresh: { [filePreviewRuntimeStore] paneID in
          await filePreviewRuntimeStore.refresh(paneID: paneID)
        },
        treeEventConsumed: { [fileSearchRuntimeStore] scope, event in
          fileSearchRuntimeStore.markActiveRootStaleAndRebuild(
            scope: scope,
            reason: event.kind.rawValue
          )
        },
        trace: { name, attributes, status in
          let span = runtimeTraceRecorder.startSpan(
            name: name,
            category: .asyncService,
            attributes: attributes
          )
          span.finish(status: status)
        },
        recordActivity: { draft in
          _ = try? activityEventStore.append(draft)
        }
      )
      let browserExternalURLOpener = BrowserExternalURLOpener()
      let browserRuntimeStore = BrowserRuntimeStore(
        webViewFactory: browserWebViewFactory,
        externalNavigationPolicy: BrowserExternalNavigationPolicy(
          externalOpener: browserExternalURLOpener.open
        ),
        diagnostics: { event in
          recordBrowserRuntimeTraceEvent(event, runtimeTraceRecorder: runtimeTraceRecorder)
        },
        contextDidUpdate: { paneID, browserContext in
          guard
            let owner = resolvedWorkspaceStore().workspace(containingPaneContentID: paneID),
            let tabID = owner.workspaceTabID,
            let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
            let pane = tab.paneContents.first(where: { $0.id == paneID }),
            pane.kind == .browser
          else {
            return
          }

          var updatedPane = pane
          updatedPane.browserContext = browserContext
          guard
            case .replaced = owner.tabStore.replacePaneContent(
              paneID,
              with: updatedPane,
              in: tabID
            )
          else {
            return
          }
          bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?.updatePaneContent(updatedPane)
          sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "browser.metadata")
        }
      )
      let snippetActions = SnippetActionHandlers(
        snippet: { id in
          try snippetStore.snippet(id: id)
        },
        create: { draft in
          let snippet = try snippetStore.create(
            id: SnippetID(UUID().uuidString),
            draft: draft,
            at: Date()
          )
          runOnMainActor { runtimeBox.runtime?.refreshSnippets() }
          return snippet
        },
        openCreateModal: {
          runOnMainActor { openSnippetCreateEditor() }
        },
        edit: { id in
          guard let snippet = try snippetStore.snippet(id: id) else {
            return
          }
          runOnMainActor {
            guard let runtime = runtimeBox.runtime else {
              openSnippetEditor(snippet)
              return
            }
            runtime.openSnippetEditor(snippet, sendIntent: openSnippetEditor)
          }
        },
        update: { id, draft in
          let snippet = try snippetStore.update(id: id, draft: draft, at: Date())
          runOnMainActor { runtimeBox.runtime?.refreshSnippets() }
          return snippet
        },
        delete: { id in
          let didDelete = try snippetStore.delete(id: id)
          if didDelete {
            runOnMainActor { runtimeBox.runtime?.refreshSnippets() }
          }
          return didDelete
        },
        copyBody: { text in
          runOnMainActor { copyToPasteboard(text) }
        },
        pasteSnippet: { paneContentID, body in
          MainActor.assumeIsolated {
            snippetPasteResult(from: terminalRuntimeRegistry.pasteText(body, to: paneContentID))
          }
        }
      )
      let workspaceTabStoreForContext:
        @MainActor @Sendable (ActionContextSnapshot) ->
          WorkspaceTabStore? =
          { context in
            let store = resolvedWorkspaceStore()
            if let tabID = context.workspaceTab?.id {
              return store.workspace(containingTabID: tabID)?.tabStore
            }
            if let workspaceID = context.workspace?.id {
              return store.workspaceRuntimeOwner(for: workspaceID)?.tabStore
            }
            return nil
          }
      let sshActions = SSHActionHandlers(
        importOpenSSHConfigAvailability: { _, context in
          isMainWindowSSHImportContext(context)
            ? .available
            : .unavailable(
              ActionUnavailable(
                reason: "SSH import is available from the main window.",
                diagnosticCode: "ssh_import_requires_main_window"))
        },
        importOpenSSHConfig: importOpenSSHConfig,
        openPicker: {
          runOnMainActor { openSSHPicker() }
        },
        createPane: { intent, context in
          MainActor.assumeIsolated {
            let store =
              workspaceTabStoreForContext(context) ?? resolvedWorkspaceStore().selectedTabStore
            let targetTabID = context.workspaceTab?.id ?? store.selectedTabID
            if let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: targetTabID) {
              guard
                let paneContent = store.reserveSSHTerminalPaneContent(
                  hostIntent: intent,
                  in: targetTabID
                )
              else {
                return .unavailable(
                  ActionUnavailable(
                    reason: "Workspace tab is no longer available.",
                    diagnosticCode: "missing_workspace_tab"
                  ))
              }
              switch surface.performAppendPaneContent(paneContent) {
              case .succeeded:
                terminalRuntimeBootstrap.prepare(paneContent, in: targetTabID)
                _ = runtimeBox.runtime?.focusPaneKeyboardOwner(
                  paneContent.id,
                  tabID: targetTabID,
                  context: context,
                  reason: .paneFocusAction
                )
                return .succeeded
              case .unavailable(let reason):
                return .unavailable(
                  ActionUnavailable(reason: "SSH pane is unavailable.", diagnosticCode: reason))
              case .rejected(let reason):
                return .unavailable(
                  ActionUnavailable(
                    reason: "SSH pane layout was rejected.",
                    diagnosticCode: reason
                  ))
              }
            }

            switch store.createSSHTerminalPane(hostIntent: intent, in: targetTabID) {
            case .created(let paneContentID):
              if let tab = store.tabs.first(where: { $0.id == targetTabID }),
                let paneContent = tab.paneContents.first(where: { $0.id == paneContentID })
              {
                terminalRuntimeBootstrap.prepare(paneContent, in: tab.id)
                _ = runtimeBox.runtime?.focusPaneKeyboardOwner(
                  paneContentID,
                  tabID: targetTabID,
                  context: context,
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
                ActionUnavailable(
                  reason: "SSH pane layout was rejected.",
                  diagnosticCode: reason
                ))
            }
          }
        }
      )
      let filePreviewExternalActions = FilePreviewExternalActions(
        modelLookup: filePreviewRuntimeStore.model(for:),
        copyToPasteboard: pasteboardCopyResult
      )
      let filePreviewActions = FilePreviewActionHandlers(
        openChooser: { dispatchContext in
          guard let runtime = runtimeBox.runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "File preview runtime is not available.",
                diagnosticCode: "missing_file_preview_runtime"
              ))
          }
          Task { @MainActor in
            let context = await runtime.contextForCwdSensitiveAction(from: dispatchContext)
            let initialDirectory =
              context.lastTerminalLikePane?.localCWD.map {
                URL(fileURLWithPath: $0, isDirectory: true)
              } ?? URL(fileURLWithPath: defaultTerminalCWD, isDirectory: true)
            let chooseRequest = ActionRequest(id: "file_preview.choose_local_file")
            switch localFilePreviewChooser(initialDirectory) {
            case .cancelled:
              return
            case .selected(let location):
              let request = ActionRequest(
                id: "file_preview.open",
                payload: ["path": .string(location.path)]
              )
              let result = runtime.actionDispatcher.dispatch(request, context: context)
              runtime.postDispatchObserver?(request, result)
            case .unavailable(let unavailable):
              recordLocalFilePreviewChooserCompletion(
                .unavailable(unavailable),
                request: chooseRequest,
                context: context,
                runtime: runtime
              )
            case .failed(let failure):
              recordLocalFilePreviewChooserCompletion(
                .failed(failure),
                request: chooseRequest,
                context: context,
                runtime: runtime
              )
            }
          }
          return .succeeded
        },
        createOrFocusPreview: { location, context in
          guard !localFilePreviewPathIsDirectory(location.path) else {
            return .unavailable(
              ActionUnavailable(
                reason: "Directories cannot be opened as file previews.",
                diagnosticCode: "file_preview_directory_unsupported"
              ))
          }
          let store =
            workspaceTabStoreForContext(context) ?? resolvedWorkspaceStore().selectedTabStore
          let targetTabID = context.workspaceTab?.id ?? store.selectedTabID
          let actionContext = context
          let previewContext = FilePreviewPaneContext(location: location)
          let result: WorkspaceTabLocalFilePreviewCreateResult
          if let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: targetTabID) {
            if let existing = store.tabs.first(where: { $0.id == targetTabID })?.paneContents.first(
              where: {
                $0.kind == .filePreview
                  && $0.filePreviewContext?.location.matchesSameLocalFile(location) == true
              })
            {
              result = .focusedExisting(existing.id)
            } else if let paneContent = store.reserveLocalFilePreviewPaneContent(
              context: previewContext,
              in: targetTabID
            ) {
              switch surface.performAppendPaneContent(paneContent) {
              case .succeeded:
                result = .created(paneContent.id)
              case .unavailable(let reason), .rejected(let reason):
                result = .layoutRejected(reason)
              }
            } else {
              result = .tabNotFound(targetTabID)
            }
          } else {
            result = store.createOrFocusLocalFilePreviewPane(
              context: previewContext,
              in: targetTabID
            )
          }
          switch result {
          case .created(let paneID), .focusedExisting(let paneID):
            _ = runtimeBox.runtime?.focusPaneKeyboardOwner(
              paneID,
              tabID: targetTabID,
              context: actionContext,
              reason: .paneFocusAction,
              scheduleFileWatchReconcile: false
            )
          case .invalidContext, .tabNotFound, .layoutRejected:
            break
          }
          return handleFilePreviewCreateResult(
            result,
            runtimeStore: filePreviewRuntimeStore,
            workspaceStore: resolvedWorkspaceStore(),
            runtimeTraceRecorder: runtimeTraceRecorder
          )
        },
        refresh: { target in
          guard let model = filePreviewRuntimeStore.model(for: PaneContentID(target.paneID)) else {
            return .failed(
              ActionDispatchFailure(
                message: "File preview model is not available.",
                diagnostic: ActionDispatchDiagnostic(
                  actionID: target.actionID,
                  domain: .fileTree,
                  severity: .error,
                  recovery: .retryable,
                  message: "File preview model is not available.",
                  diagnosticCode: "file_preview_model_missing"
                )
              ))
          }
          Task { @MainActor in
            await filePreviewRuntimeStore.refresh(paneID: model.paneID)
          }
          return .succeeded
        },
        copyPath: filePreviewExternalActions.copyPath,
        copySelectionAvailability: filePreviewExternalActions.copySelectionAvailability,
        copySelection: filePreviewExternalActions.copySelection,
        revealInFinder: filePreviewExternalActions.reveal,
        openExternally: filePreviewExternalActions.open
      )
      let fileTreeExternalActions = FileTreeExternalActions(
        copyToPasteboard: pasteboardCopyResult,
        revealInFinder: fileTreeRevealInFinder,
        openExternally: fileTreeOpenExternally
      )
      let traceFileTreeActionResult:
        @MainActor (FileTreeActionResult, FileTreeActionTarget, ActionContextSnapshot) -> Void =
          { result, target, context in
            let resultStatus: String
            let traceStatus: RuntimeTraceStatus
            let diagnosticCode: String?
            switch result {
            case .succeeded:
              resultStatus = "succeeded"
              traceStatus = .succeeded
              diagnosticCode = nil
            case .unavailable(let unavailable):
              resultStatus = "unavailable"
              traceStatus = .succeeded
              diagnosticCode = unavailable.diagnosticCode
            case .failed(let failure):
              resultStatus = "failed"
              traceStatus = .failed
              diagnosticCode = failure.diagnostic.diagnosticCode
            }

            var attributes: [String: RuntimeTraceAttributeValue] = [
              "action.id": .string(target.actionID.rawValue),
              "file_tree.action_result": .string(resultStatus),
              "panel.mode": .string(context.activePanelMode?.rawValue ?? "none"),
            ]
            if let workspaceID = context.workspace?.id {
              attributes["workspace.id"] = .string(workspaceID.rawValue)
            }
            if let workspaceTabID = context.workspaceTab?.id {
              attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
            }
            if let paneID = context.lastTerminalLikePane?.id {
              attributes["pane.id"] = .string(paneID.rawValue)
            }
            if let path = target.path {
              attributes["path"] = .string(LocalFileTreeDiagnostics.displayPath(path))
            }
            if let rootPath = target.rootPath {
              attributes["root.path"] = .string(LocalFileTreeDiagnostics.displayPath(rootPath))
            }
            if let diagnosticCode {
              attributes["diagnostic.code"] = .string(diagnosticCode)
            }
            runtimeTraceRecorder.startSpan(
              name: "file.tree.action_dispatch_result",
              category: .action,
              attributes: attributes
            ).finish(status: traceStatus)
          }
      let recordFileTreeActionResult:
        @MainActor (FileTreeActionResult, FileTreeActionTarget, ActionContextSnapshot) ->
          FileTreeActionResult =
          { result, target, context in
            traceFileTreeActionResult(result, target, context)
            guard case .failed(let failure) = result else {
              return result
            }
            _ = try? activityEventStore.append(
              ActivityEventDraft(
                category: .fileTree,
                eventType: "file_tree.action.failed",
                severity: .error,
                status: .failed,
                summary: failure.message,
                message: failure.diagnostic.message,
                actionID: target.actionID,
                diagnosticCode: failure.diagnostic.diagnosticCode,
                recovery: failure.diagnostic.recovery,
                attentionState: .unread,
                context: ActivityEventContext(
                  workspaceID: context.workspace?.id,
                  workspaceTabID: context.workspaceTab?.id,
                  paneID: context.lastTerminalLikePane?.id,
                  scopeType: .panel,
                  scopeID: PanelModeID.files.rawValue
                ),
                metadata: target.path.map {
                  ["path": .string(LocalFileTreeDiagnostics.displayPath($0))]
                }
                  ?? [:]
              ))
            return result
          }
      let fileTreeActions = FileTreeActionHandlers(
        refresh: { target, context in
          let result = fileTreeRuntimeStore.refresh(target, context: context)
          if case .succeeded = result,
            let tabID = context.workspaceTab?.id,
            let treeState = fileTreeRuntimeStore.model(for: tabID)?.state,
            let rootContext = treeState.rootContext,
            target.path == nil || target.path == rootContext.rootPath
          {
            fileSearchRuntimeStore.retryFailedActiveRoot(
              rootContext: rootContext,
              context: context,
              fileTreePanelState: treeState,
              liveTabIDs: Set(
                workspaceStore?.workspaces.flatMap { $0.tabStore.tabs.map(\.id) } ?? [tabID]
              )
            )
          }
          return recordFileTreeActionResult(result, target, context)
        },
        openPreview: { target, context in
          let result = fileTreeRuntimeStore.openPreview(target, context: context) {
            location,
            previewContext in
            var payload: [String: ActionPayload] = [
              "path": .string(location.path)
            ]
            if let rootPath = location.rootPath {
              payload["root_path"] = .string(rootPath)
            }
            let request = ActionRequest(id: target.actionID, payload: payload)
            return filePreviewActions.open(request, previewContext).filePreviewActionResult
          }
          return recordFileTreeActionResult(result, target, context)
        },
        copyPath: { target, context in
          let result = fileTreeRuntimeStore.copyPath(
            target,
            context: context,
            externalActions: fileTreeExternalActions
          )
          return recordFileTreeActionResult(result, target, context)
        },
        copyRelativePath: { target, context in
          let result = fileTreeRuntimeStore.copyRelativePath(
            target,
            context: context,
            externalActions: fileTreeExternalActions
          )
          return recordFileTreeActionResult(result, target, context)
        },
        revealInFinder: { target, context in
          let result = fileTreeRuntimeStore.revealInFinder(
            target,
            context: context,
            externalActions: fileTreeExternalActions
          )
          return recordFileTreeActionResult(result, target, context)
        },
        openExternally: { target, context in
          let result = fileTreeRuntimeStore.openExternally(
            target,
            context: context,
            externalActions: fileTreeExternalActions
          )
          return recordFileTreeActionResult(result, target, context)
        },
        toggleDotfiles: { target, context in
          let result = fileTreeRuntimeStore.toggleDotfiles(target, context: context)
          return recordFileTreeActionResult(result, target, context)
        },
        toggleNoise: { target, context in
          let result = fileTreeRuntimeStore.toggleNoise(target, context: context)
          return recordFileTreeActionResult(result, target, context)
        }
      )
      let fileSearchDiagnosticActions = FileSearchDiagnosticActionHandlers(
        rebuildIndexes: { target, context in
          guard Thread.isMainThread else {
            return .failed(
              FileSearchDiagnosticActionHandlers.failure(
                target.actionID,
                "File search diagnostics must run on the main thread.",
                "file_search_diagnostics_off_main_thread"
              ))
          }
          return MainActor.assumeIsolated {
            fileSearchRuntimeStore.rebuildCurrentRoot(
              actionID: target.actionID,
              target: target,
              context: context
            )
          }
        },
        resetFileSearchIndex: { target, context in
          guard Thread.isMainThread else {
            return .failed(
              FileSearchDiagnosticActionHandlers.failure(
                target.actionID,
                "File search diagnostics must run on the main thread.",
                "file_search_diagnostics_off_main_thread"
              ))
          }
          return MainActor.assumeIsolated {
            fileSearchRuntimeStore.resetCurrentRoot(
              actionID: target.actionID,
              target: target,
              context: context
            )
          }
        }
      )
      let nvimActions = NvimActionHandlers(
        openFileAvailability: { request, context in
          guard Thread.isMainThread else {
            return .unavailable(
              ActionUnavailable(
                reason: "Nvim action must run on the main thread.",
                diagnosticCode: "nvim_off_main_thread"
              ))
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(nvimActionUnavailable("nvim_instance_missing"))
            }
            return nvimOpenFileAvailability(request, context: context, runtime: runtime)
          }
        },
        openFile: { request, context in
          guard Thread.isMainThread else {
            return .failed(
              nvimActionFailure("tool.nvim.open_file", diagnosticCode: "nvim_off_main_thread")
            )
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(nvimActionUnavailable("nvim_instance_missing"))
            }
            return openFileInRegisteredNvim(
              request,
              context: context,
              runtime: runtime,
              rpcClient: nvimRPCClient
            )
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
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(nvimActionUnavailable("nvim_instance_missing"))
            }
            switch nvimOpenFileTarget(paneID: nil, context: context, runtime: runtime) {
            case .success:
              return .available
            case .failure(let unavailable):
              return .unavailable(unavailable)
            }
          }
        },
        openFileInIbudo: { request, context in
          guard Thread.isMainThread else {
            return .failed(
              nvimActionFailure(
                "tool.nvim.open_file_in_ibudo",
                diagnosticCode: "nvim_off_main_thread"
              )
            )
          }
          return MainActor.assumeIsolated {
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(nvimActionUnavailable("nvim_instance_missing"))
            }
            return openFilePreviewFromRegisteredNvim(request, context: context, runtime: runtime)
          }
        }
      )
      let browserActions = BrowserActionHandlers(
        openURL: { request, context in
          let actions = BrowserOpenURLRuntimeActions(
            workspaceStore: resolvedWorkspaceStore(),
            surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:),
            runtimeStore: browserRuntimeStore,
            externalOpener: browserExternalURLOpener.open,
            focusPane: { paneID, tabID, actionContext in
              _ = runtimeBox.runtime?.focusPaneKeyboardOwner(
                paneID,
                tabID: tabID,
                context: actionContext,
                reason: .paneFocusAction
              )
            },
            scheduleReconcile: {
              runtimeBox.runtime?.scheduleBrowserRuntimeReconcile()
                ?? browserRuntimeStore.reconcile(
                  livePaneContentIDs: Self.liveBrowserPaneContentIDs(
                    in: resolvedWorkspaceStore()
                  )
                )
            },
            scheduleSessionPersistence: { reason in
              sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: reason)
            }
          )
          return actions.openURL(request, context: context)
        }
      )
      let focusTabActionContextProvider = FocusTabActionContextProvider()
      let registry = try ActionRegistry.builtIns(
        shellActions: shellActions,
        workspaceActions: .runtimeBacked {
          runtimeBox.runtime
        },
        workspaceTabActions: .storeBacked(
          storeProvider: { resolvedWorkspaceStore().selectedTabStore },
          storeProviderForContext: workspaceTabStoreForContext,
          terminalRuntimeBootstrap: terminalRuntimeBootstrap,
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          focusPaneKeyboardOwner: { tabID, paneID, context in
            guard let runtime = runtimeBox.runtime else {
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
            runtimeBox.runtime?.scheduleFileTreeRuntimeReconcile()
          },
          onTabClosed: { _, terminalPaneIDs in
            runtimeBox.runtime?.removeTerminalContextProviders(for: terminalPaneIDs)
            runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
            runtimeBox.runtime?.scheduleFileTreeRuntimeReconcile()
            runtimeBox.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
            runtimeBox.runtime?.scheduleBrowserRuntimeReconcile()
          }
        ),
        paneActions: .storeBacked(
          storeProvider: { resolvedWorkspaceStore().selectedTabStore },
          storeProviderForContext: workspaceTabStoreForContext,
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          runtimeTraceRecorder: runtimeTraceRecorder,
          activityEventStore: activityEventStore,
          lastPaneExitPolicy: configuration?.config.terminal.whenLastPaneExits ?? .default,
          onPaneClosed: { paneID in
            runtimeBox.runtime?.removeTerminalContextProviders(for: paneID)
            runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
            runtimeBox.runtime?.scheduleFileTreeRuntimeReconcile()
            runtimeBox.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
            runtimeBox.runtime?.releaseBrowserRuntime(for: paneID)
            runtimeBox.runtime?.scheduleBrowserRuntimeReconcile()
          },
          onTabClosed: { _, terminalPaneIDs in
            runtimeBox.runtime?.removeTerminalContextProviders(for: terminalPaneIDs)
            runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
            runtimeBox.runtime?.scheduleFileTreeRuntimeReconcile()
            runtimeBox.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
            runtimeBox.runtime?.scheduleBrowserRuntimeReconcile()
          },
          navigationBroker: {
            runtimeBox.runtime?.toolPaneNavigationBroker()
          },
          claimPaneKeyboardFocus: { tabID, paneID, context, reason in
            guard let runtime = runtimeBox.runtime else {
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
            runtimeBox.runtime?.paneHasKeyboardFocus(
              paneID,
              tabID: tabID,
              context: context
            ) == true
          },
          surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
        ),
        composerActions: .storeBacked(
          storeProvider: { resolvedWorkspaceStore().selectedTabStore },
          storeProviderForContext: workspaceTabStoreForContext,
          storeProviderForTabID: { tabID in
            resolvedWorkspaceStore().workspace(containingTabID: tabID)?.tabStore
          },
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          runtimeTraceRecorder: runtimeTraceRecorder,
          refreshActionProjection: {
            runtimeBox.runtime?.refreshActionContextProjection(
              refreshingCommandPaletteContext: true
            )
          },
          claimComposerFocus: { tabID, context, reason in
            guard let runtime = runtimeBox.runtime else {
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
            runtimeBox.runtime?.focusTransitionCoordinator
              .finishRestorableFocusClaimAsFocusClaim(handle, reason: reason) == true
          },
          focusPaneKeyboardOwner: { tabID, paneID, context, reason in
            guard let runtime = runtimeBox.runtime else {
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
        ),
        terminalConfigActions: terminalConfigActions,
        inputActions: InputSendKeyActionHandlers(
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
                RuntimeLaunchBootstrap.inputKeyDeliveryFailure(
                  "Key input delivery is unavailable.",
                  diagnosticCode: "input_key_off_main_thread"
                )
              )
            }
            return MainActor.assumeIsolated {
              inputKeyDeliveryService.sendKey(request, context: context)
            }
          }
        ),
        sshActions: sshActions,
        browserActions: browserActions,
        filePreviewActions: filePreviewActions,
        fileTreeActions: fileTreeActions,
        fileSearchDiagnosticActions: fileSearchDiagnosticActions,
        nvimActions: nvimActions,
        tmuxActions: TmuxActionHandlers(
          selectSession: { request, context in
            guard Thread.isMainThread else {
              return .failed(
                RuntimeLaunchBootstrap.tmuxActionFailure(
                  "tool.tmux.select_session",
                  diagnosticCode: "tmux_off_main_thread"
                )
              )
            }
            return MainActor.assumeIsolated {
              guard let runtime = runtimeBox.runtime else {
                return .unavailable(
                  RuntimeLaunchBootstrap.tmuxActionUnavailable("tmux_runtime_missing"))
              }
              return runtime.selectTmuxSession(request, context: context)
            }
          },
          selectWindow: { request, context in
            guard Thread.isMainThread else {
              return .failed(
                RuntimeLaunchBootstrap.tmuxActionFailure(
                  "tool.tmux.select_window",
                  diagnosticCode: "tmux_off_main_thread"
                )
              )
            }
            return MainActor.assumeIsolated {
              guard let runtime = runtimeBox.runtime else {
                return .unavailable(
                  RuntimeLaunchBootstrap.tmuxActionUnavailable("tmux_runtime_missing"))
              }
              return runtime.selectTmuxWindow(request, context: context)
            }
          },
          selectPane: { request, context in
            guard Thread.isMainThread else {
              return .failed(
                RuntimeLaunchBootstrap.tmuxActionFailure(
                  "tool.tmux.select_pane",
                  diagnosticCode: "tmux_off_main_thread"
                )
              )
            }
            return MainActor.assumeIsolated {
              guard let runtime = runtimeBox.runtime else {
                return .unavailable(
                  RuntimeLaunchBootstrap.tmuxActionUnavailable("tmux_runtime_missing"))
              }
              return runtime.selectTmuxPane(request, context: context)
            }
          }
        ),
        gitActions: GitActionHandlers(
          openChanges: { _, selectedFile, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.openChangesPaneFromFocusedGitContext(
              actionContext: context,
              selectedFile: selectedFile
            )
          },
          refresh: { _, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.refreshFocusedRepo(context: context)
          },
          stageAll: { _, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.stageAll(context: context)
          },
          unstageAll: { _, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.unstageAll(context: context)
          },
          stageFile: { _, path, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.stageFile(path: path, context: context)
          },
          unstageFile: { _, path, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.unstageFile(path: path, context: context)
          },
          commit: { _, message, context in
            guard let runtime = runtimeBox.runtime else {
              return .unavailable(GitActionHandlers.unavailableRuntime())
            }
            return runtime.gitFocusedRepoRuntimeStore.commit(message: message, context: context)
          }),
        sessionRestoreDiagnosticActions: SessionRestoreDiagnosticActionHandlers(
          resetSessionRestore: { request, context, confirmation in
            guard Thread.isMainThread else {
              return RuntimeLaunchBootstrap.sessionRestoreResetFailure(
                actionID: request.id,
                message: "Session restore reset must run on the main thread.",
                diagnosticCode: "session_restore_reset_off_main_thread"
              )
            }
            return MainActor.assumeIsolated {
              guard let coordinator = sessionPersistenceCoordinatorBox.coordinator else {
                return RuntimeLaunchBootstrap.sessionRestoreResetFailure(
                  actionID: request.id,
                  message: "Session restore diagnostics are not available yet.",
                  diagnosticCode: "missing_session_restore_diagnostics"
                )
              }
              return SessionRestoreDiagnosticActionHandlers.coordinatorBacked(coordinator)
                .resetSessionRestore(request, context, confirmation)
            }
          }
        ),
        snippetActions: snippetActions
      )
      let initializedSessionPersistenceCoordinator = SessionPersistenceCoordinator(
        sessionStore: SessionStore(database: database),
        writeSnapshotProvider: {
          SessionPersistenceWriteSnapshot(workspaceStore: resolvedWorkspaceStore())
        },
        actionRegistry: registry,
        windowMetadataProvider: windowMetadataProvider,
        scheduler: sessionPersistenceScheduler,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        startsApplyingRestore: startupRestoreApplication.appliesRestore,
        startsPreservingStartupRows: startupRestoreApplication.preservesSavedRows
      )
      sessionPersistenceCoordinator = initializedSessionPersistenceCoordinator
      sessionPersistenceCoordinatorBox.coordinator = initializedSessionPersistenceCoordinator
      restoreApplicationCoordinatorHook?(initializedSessionPersistenceCoordinator)
      let shouldFinishStartupRestoreApplication = startupRestoreApplication.appliesRestore
      defer {
        if shouldFinishStartupRestoreApplication {
          initializedSessionPersistenceCoordinator.finishApplyingRestore()
        }
      }
      let workspaceLaunchState = workspaceStoreLaunchState(
        restorePlan: restorePlan,
        workspaceIDGenerator: workspaceIDGenerator,
        workspaceTabIDGenerator: workspaceTabIDGenerator,
        defaultTerminalCWD: defaultTerminalCWD,
        workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
      workspaceStore = workspaceLaunchState.workspaceStore
      let activeWorkspaceStore = resolvedWorkspaceStore()
      let workspaceTabStore = activeWorkspaceStore.selectedTabStore
      let paneKeyboardFocusState = PaneKeyboardFocusState()
      let pendingBrowserWebViewFocusRequests = PendingBrowserWebViewFocusRequests()
      let workspaceRuntimeAccess = WorkspaceRuntimeAccess(
        workspaceStore: activeWorkspaceStore,
        bonsplitSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        terminalContextProviders: {
          runtimeBox.runtime?.terminalContextProviderSnapshot()
            ?? TerminalContextProviderStore().snapshot()
        }
      )
      focusTabActionContextProvider.lookup = { tabID, focusedWindowID in
        runtimeBox.runtime?.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
          ?? workspaceRuntimeAccess.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
      }
      let terminalMetadataCoordinator = TerminalMetadataCoordinator(
        workspaceTabStore: workspaceTabStore,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        traceRecorder: { event in
          TerminalRuntimeBootstrap.recordTraceEvent(
            event,
            runtimeTraceRecorder: runtimeTraceRecorder,
            activityEventStore: activityEventStore
          )
        },
        activityEventStore: activityEventStore,
        scheduler: terminalMetadataScheduler,
        paneOwnerProvider: { paneContentID in
          resolvedWorkspaceStore().workspace(containingPaneContentID: paneContentID)
        },
        selectedWorkspaceTabStoreProvider: {
          resolvedWorkspaceStore().selectedTabStore
        },
        onSessionMetadataChanged: {
          sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "terminal.metadata")
        },
        onProjectionInvalidated: {
          terminalMetadataProjectionInvalidationObserver?()
        },
        onTerminalContextMetadataChanged: {
          workspaceProjectionInvalidationObserver?()
          runtimeBox.runtime?.scheduleFileTreeRuntimeReconcile()
          runtimeBox.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
          Self.refreshCommandPaletteResultsIfOpen(
            controller: controllerBox.controller
          ) { focusedWindowID in
            runtimeBox.runtime?.currentActionContext(focusedWindowID: focusedWindowID)
              ?? workspaceRuntimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
          }
          localControlRuntimeIdentity.recordContextMutation(from: resolvedWorkspaceStore())
        },
        syncVisiblePaneContent: { workspaceTabID, paneContent in
          terminalMetadataVisiblePaneSync?(workspaceTabID, paneContent)
        }
      )
      terminalRuntimeRegistry.bindMetadataHandler {
        [weak terminalMetadataCoordinator] paneContentID, signal in
        terminalMetadataCoordinator?.handle(signal, for: paneContentID)
      }
      let effectivePostDispatchObserver = composeActionPostDispatchObservers(
        postDispatchObserver,
        { request, result in
          initializedSessionPersistenceCoordinator.recordDispatch(request: request, result: result)
          if case .succeeded = result {
            if request.id == "file_tree.open_preview" {
              runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile(previewWatchOnly: true)
            } else if Self.shouldReconcileFileWatchSubscriptionsAfterDispatch(request.id) {
              runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
              runtimeBox.runtime?.scheduleFileTreeRuntimeReconcile()
            }
          }
          recordLocalControlContextMutationIfNeeded(
            request: request,
            result: result,
            registry: registry,
            isDurableSessionAction: initializedSessionPersistenceCoordinator
              .isDurableSessionAction,
            identity: localControlRuntimeIdentity,
            workspaceStore: activeWorkspaceStore
          )
          if case .succeeded(let receipt) = result,
            receipt.actionID.rawValue == "workspace_tab.select"
          {
            runtimeBox.runtime?.refreshActionContextProjection()
          }
        }
      )
      let effectiveWorkspaceTabMutationObserver = composeWorkspaceTabStoreMutationObservers(
        workspaceTabMutationObserver,
        { notification in
          if case .succeeded = notification.result {
            runtimeBox.runtime?.removeTerminalContextProviders(
              for: notification.removedTerminalPaneIDs)
          }
          initializedSessionPersistenceCoordinator.recordWorkspaceTabStoreMutation(notification)
          recordLocalControlWorkspaceTabMutationIfNeeded(
            notification,
            registry: registry,
            isDurableSessionAction: initializedSessionPersistenceCoordinator
              .isDurableSessionAction,
            identity: localControlRuntimeIdentity,
            workspaceStore: activeWorkspaceStore
          )
        }
      )
      let terminalExitRouter = TerminalExitRouter(
        store: workspaceTabStore,
        registry: terminalRuntimeRegistry,
        bootstrap: terminalRuntimeBootstrap,
        bonsplitSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        lastPaneExitPolicy: configuration?.config.terminal.whenLastPaneExits ?? .default,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        paneOwnerProvider: { paneContentID in
          resolvedWorkspaceStore().workspace(containingPaneContentID: paneContentID)
        },
        selectedWorkspaceTabStoreProvider: {
          resolvedWorkspaceStore().selectedTabStore
        },
        workspaceTabMutationObserver: effectiveWorkspaceTabMutationObserver,
        focusPane: { paneID, tabID in
          guard let runtime = runtimeBox.runtime else {
            return
          }
          _ = runtime.focusPaneKeyboardOwner(
            paneID,
            tabID: tabID,
            context: runtime.currentActionContext(focusedWindowID: nil),
            reason: .paneFocusAction
          )
        }
      )
      terminalRuntimeRegistry.bindProcessExitHandler {
        [weak terminalExitRouter] paneContentID, report in
        terminalExitRouter?.handleExit(paneContentID: paneContentID, report: report)
      }
      let actionDispatcher = ActionDispatcher(
        registry: registry,
        availabilityRejectionObserver: { request, context, unavailable in
          guard Thread.isMainThread else {
            return
          }
          MainActor.assumeIsolated {
            ComposerActionHandlers.handleSendAvailabilityRejection(
              request: request,
              context: context,
              unavailable: unavailable,
              storeProvider: { workspaceTabStore },
              storeProviderForContext: workspaceTabStoreForContext,
              runtimeTraceRecorder: runtimeTraceRecorder,
              refreshActionProjection: {
                runtimeBox.runtime?.refreshActionContextProjection(
                  refreshingCommandPaletteContext: true
                )
              }
            )
            if request.id == "git.open_changes" {
              runtimeBox.runtime?.recordChangesPaneCaptureUnavailable(
                actionContext: context,
                unavailable: unavailable
              )
            }
            if request.id.rawValue.hasPrefix("file_tree.") {
              traceFileTreeActionResult(
                .unavailable(unavailable),
                fileTreeActionTarget(from: request),
                context
              )
            }
            traceUnavailableOperation(
              runtimeTraceRecorder: runtimeTraceRecorder,
              request: request,
              context: context,
              unavailable: unavailable,
              store: workspaceTabStore
            )
          }
        }
      )
      let commandRoutingRuntime = try runtimeTraceRecorder.withSpan(
        name: "startup.command_routing",
        category: .startup,
        parent: runtimeSpan.context
      ) {
        let runtime = CommandRoutingLaunchBootstrap.runtime(
          configuration: configuration,
          registry: registry,
          dispatcher: actionDispatcher,
          actionObservationSuppressor: { request, perform in
            initializedSessionPersistenceCoordinator.withActionMediatedObservationSuppression(
              for: request,
              perform: perform
            )
          }
        )
        CommandRoutingLaunchBootstrap.recordShortcutDiagnostics(runtime, recorder: recorder)
        return runtime
      }
      var localControlTmuxLifecycle = LocalControlTmuxIdentityLifecycle(
        register: { hint, instanceID in
          guard let runtime = runtimeBox.runtime else {
            return .instanceMismatch
          }
          let result = runtime.recordTmuxIdentityHintResult(hint, instanceID: instanceID)
          if result.isAccepted {
            runtime.scheduleTmuxContextRefreshIfNeeded(for: hint.paneContentID)
          }
          return result
        },
        update: { hint, instanceID in
          guard let runtime = runtimeBox.runtime else {
            return .instanceMismatch
          }
          let result = runtime.updateTmuxIdentityHintResult(hint, instanceID: instanceID)
          if result.isAccepted {
            runtime.scheduleTmuxContextRefreshIfNeeded(for: hint.paneContentID)
          }
          return result
        },
        heartbeat: { instanceID, observedAt, paneID in
          runtimeBox.runtime?.refreshTmuxIdentityHint(
            instanceID: instanceID,
            observedAt: observedAt,
            for: paneID
          ) ?? false
        },
        unregister: { instanceID, paneID in
          runtimeBox.runtime?.unregisterTmuxIdentityHint(instanceID: instanceID, for: paneID)
            ?? false
        },
        identityHint: { paneID in
          runtimeBox.runtime?.tmuxIdentityHint(for: paneID)
        }
      )
      localControlTmuxLifecycle.contextPreflight = { context in
        guard let runtime = runtimeBox.runtime else {
          return context
        }
        return await runtime.contextForCwdSensitiveAction(from: context)
      }
      let localControlEndpoint = startLocalControlEndpoint(
        identity: localControlRuntimeIdentity,
        workspaceStore: activeWorkspaceStore,
        commandRoutingRuntime: commandRoutingRuntime,
        runtimeTraceRecorder: runtimeTraceRecorder,
        postDispatchObserver: effectivePostDispatchObserver,
        terminalContextProviders: {
          runtimeBox.runtime?.terminalContextProviderSnapshot()
            ?? TerminalContextProviderStore().snapshot()
        },
        nvimLifecycle: LocalControlNvimProviderLifecycle(
          register: { provider, paneID in
            runtimeBox.runtime?.recordNvimRegistration(provider, for: paneID) ?? false
          },
          update: { provider, paneID in
            runtimeBox.runtime?.recordNvimUpdate(provider, for: paneID) ?? false
          },
          heartbeat: { instanceID, lastSeenAt, staleAfter, receivedAt, paneID in
            runtimeBox.runtime?.recordNvimHeartbeat(
              instanceID: instanceID,
              lastSeenAt: lastSeenAt,
              staleAfter: staleAfter,
              receivedAt: receivedAt,
              for: paneID
            ) ?? false
          },
          unregister: { instanceID, paneID in
            runtimeBox.runtime?.unregisterNvimProvider(instanceID: instanceID, for: paneID)
              ?? false
          },
          provider: { paneID in
            runtimeBox.runtime?.terminalContextProviderSnapshot().nvimProvider(for: paneID)
              ?? NvimTerminalContextProviderSnapshot()
          }
        ),
        tmuxLifecycle: localControlTmuxLifecycle,
        factory: localControlEndpointFactory
      )
      localControlEndpointEnvironmentReference.endpoint = localControlEndpoint
      terminalRuntimeBootstrap.prepareExistingTerminals(
        in: workspaceTabStore, launchMode: workspaceLaunchState.initialTerminalLaunchMode)
      if workspaceLaunchState.initialTerminalLaunchMode == .deferRestoredSession,
        let restoredWorkspaces = restorePlan.flatMap(restoredWorkspaceRecords(from:))
      {
        for request in restoredBrowserRuntimeRequests(in: restoredWorkspaces) {
          browserRuntimeStore.recordRestoreDeferred(request)
        }
        terminalRuntimeBootstrap.prepareRestoredTerminals(
          in: restoredWorkspaces,
          restoredLocalTerminalPaneIDs: Set(restorePlan?.restoredTerminalPaneIDs ?? []),
          restoredSSHTerminalPaneIDs: Set(restorePlan?.restoredSSHTerminalPaneIDs ?? [])
        )
      }
      bonsplitWorkspaceTabSurfaceRegistry.transitionSelection(
        to: workspaceTabStore.selectedTabID,
        activeTabIDs: Set(workspaceTabStore.tabs.map(\.id))
      )
      let focusTraceRecorder = FocusTransitionTraceRecorder(traceRecorder: runtimeTraceRecorder)
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
        focusTraceRecorder.recordRouteContext(attributes: attributes)
        if case .string(let diagnosticCode) = attributes["diagnostic.code"] {
          focusTraceRecorder.recordDivergenceDetected(
            diagnosticCode: diagnosticCode,
            attributes: attributes
          )
        }
      }
      CommandPaletteFocusDiagnostics.recordFirstResponderRequest = { attributes, status in
        focusTraceRecorder.recordFirstResponderRequest(attributes: attributes, status: status)
      }
      func focusTerminalRuntimeIfNeeded(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        store: WorkspaceTabStore,
        intendedWindowID: String? = nil
      ) {
        guard
          store.tabs
            .first(where: { $0.id == tabID })?
            .paneContents
            .first(where: { $0.id == paneID })?
            .kind
            .isTerminalLike == true
        else {
          return
        }
        terminalRuntimeRegistry.focus(paneID, intendedWindowID: intendedWindowID)
      }
      func isMouseDownEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
          return true
        default:
          return false
        }
      }
      func eventHitView(_ event: NSEvent) -> NSView? {
        guard let window = event.window, let contentView = window.contentView else {
          return nil
        }
        let point = contentView.convert(event.locationInWindow, from: nil)
        return contentView.hitTest(point)
      }
      func browserRuntimeFocusWouldStealBrowserAddressTextInputWithOverride() -> Bool {
        if let override = browserRuntimeFocusSuppressionOverride {
          return override()
        }
        return browserRuntimeFocusWouldStealBrowserAddressTextInput()
      }
      func browserRuntimeFocusWouldStealBrowserAddressTextInput() -> Bool {
        if let event = NSApp.currentEvent, isMouseDownEvent(event),
          isBrowserAddressTextInput(eventHitView(event))
        {
          return true
        }
        if let responder = NSApp.currentEvent?.window?.firstResponder,
          isBrowserAddressTextInput(responder)
        {
          return true
        }
        return isBrowserAddressTextInput(NSApp.keyWindow?.firstResponder)
      }
      func recordBrowserWebViewFocusTrace(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        phase: String,
        outcome: BrowserWebViewFocusOutcome? = nil,
        diagnosticCode: String? = nil,
        handle: BrowserRuntimeHandle? = nil
      ) {
        let window = handle?.webView.hostView.window
        let firstResponder = window?.firstResponder
        let span = runtimeTraceRecorder.startSpan(
          name: "browser.focus",
          category: .diagnostics,
          attributes: [
            "browser.focus.phase": .string(phase),
            "browser.focus.outcome": outcome.map { .string($0.rawValue) } ?? .null,
            "browser.focus.pending": .bool(pendingBrowserWebViewFocusRequests.contains(paneID)),
            "diagnostic.code": diagnosticCode.map(RuntimeTraceAttributeValue.string) ?? .null,
            "pane.id": .string(paneID.rawValue),
            "workspace_tab.id": .string(tabID.rawValue),
            "window.id": window.map { .string("window-\($0.windowNumber)") } ?? .null,
            "appkit.first_responder.class": firstResponder.map {
              .string(String(describing: type(of: $0)))
            } ?? .null,
          ]
        )
        span.finish(status: diagnosticCode == nil ? .succeeded : .failed)
      }
      func applyBrowserRuntimeFocus(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        handle: BrowserRuntimeHandle,
        phase: String
      ) -> BrowserWebViewFocusOutcome {
        let outcome = handle.webView.focus()
        switch outcome {
        case .focused:
          pendingBrowserWebViewFocusRequests.remove(paneID)
        case .webViewNotInWindow, .focusRejected:
          pendingBrowserWebViewFocusRequests.insert(paneID)
        }
        recordBrowserWebViewFocusTrace(
          paneID: paneID,
          tabID: tabID,
          phase: phase,
          outcome: outcome,
          diagnosticCode: outcome == .focused ? nil : outcome.rawValue,
          handle: handle
        )
        return outcome
      }
      func reassertBrowserRuntimeFocusAfterPaneClick(
        paneID: PaneContentID,
        tabID: WorkspaceTabID
      ) {
        browserFocusRetryScheduler.schedule {
          guard
            paneKeyboardFocusState.paneID(in: tabID) == paneID,
            !browserRuntimeFocusWouldStealBrowserAddressTextInput(),
            let handle = browserRuntimeStore.handle(for: paneID)
          else {
            return
          }
          _ = applyBrowserRuntimeFocus(
            paneID: paneID,
            tabID: tabID,
            handle: handle,
            phase: "deferred_reassertion"
          )
        }
      }
      func focusBrowserRuntimeIfNeeded(
        paneID: PaneContentID,
        tabID: WorkspaceTabID,
        store: WorkspaceTabStore
      ) {
        guard
          store.tabs
            .first(where: { $0.id == tabID })?
            .paneContents
            .first(where: { $0.id == paneID })?
            .kind == .browser
        else {
          return
        }
        guard !browserRuntimeFocusWouldStealBrowserAddressTextInputWithOverride() else {
          recordBrowserWebViewFocusTrace(
            paneID: paneID,
            tabID: tabID,
            phase: "suppressed",
            diagnosticCode: "browser_address_text_input_focused"
          )
          return
        }
        guard let handle = browserRuntimeStore.handle(for: paneID) else {
          recordBrowserWebViewFocusTrace(
            paneID: paneID,
            tabID: tabID,
            phase: "missing_handle",
            diagnosticCode: "browser_runtime_handle_missing"
          )
          return
        }
        _ = applyBrowserRuntimeFocus(
          paneID: paneID,
          tabID: tabID,
          handle: handle,
          phase: "immediate"
        )
        reassertBrowserRuntimeFocusAfterPaneClick(paneID: paneID, tabID: tabID)
      }
      let focusTransitionCoordinator = FocusTransitionCoordinator(
        dispatchPaneFocus: { paneID, context in
          let tabID =
            context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
          let store =
            workspaceTabStoreForContext(context) ?? workspaceRuntimeAccess.selectedTabStore
          if bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID) == nil {
            guard
              let tab = store.tabs.first(where: { $0.id == tabID }),
              let pane = tab.paneContents.first(where: { $0.id == paneID })
            else {
              return .unavailable(
                ActionUnavailable(
                  reason: "Pane focus target is no longer available.",
                  diagnosticCode: "pane_focus_target_missing"
                ))
            }
            _ = store.selectPaneContent(paneID, in: tabID)
            if pane.kind.isTerminalLike {
              focusTerminalRuntimeIfNeeded(
                paneID: paneID,
                tabID: tabID,
                store: store,
                intendedWindowID: context.focusedWindowID
              )
            }
            if pane.kind == .browser {
              focusBrowserRuntimeIfNeeded(paneID: paneID, tabID: tabID, store: store)
            }
            return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
          }
          if let tab = store.tabs.first(where: { $0.id == tabID }),
            tab.focusState.selectedPaneContentID == paneID,
            let pane = tab.paneContents.first(where: { $0.id == paneID })
          {
            if pane.kind.isTerminalLike {
              focusTerminalRuntimeIfNeeded(
                paneID: paneID,
                tabID: tabID,
                store: store,
                intendedWindowID: context.focusedWindowID
              )
            }
            if pane.kind == .browser {
              focusBrowserRuntimeIfNeeded(paneID: paneID, tabID: tabID, store: store)
            }
            return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
          }
          let request = ActionRequest(
            id: "pane.focus",
            payload: [
              "workspace_tab_id": .string(tabID.rawValue),
              "pane_id": .string(paneID.rawValue),
            ]
          )
          let target = PaneActionTarget.resolve(request: request, context: context, store: store)
          let result = PaneActionHandlers.dispatchFocus(
            target: target,
            store: store,
            terminalRuntimeRegistry: terminalRuntimeRegistry,
            surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
          )
          if case .succeeded = result {
            focusTerminalRuntimeIfNeeded(
              paneID: paneID,
              tabID: tabID,
              store: store,
              intendedWindowID: context.focusedWindowID
            )
            focusBrowserRuntimeIfNeeded(paneID: paneID, tabID: tabID, store: store)
          }
          return result
        },
        terminalRuntimeFocusedPaneID: { terminalRuntimeRegistry.focusedPaneID },
        isCommandPaletteOpen: { controllerBox.controller?.isOpen == true },
        isComposerFocused: { AppShellRouteContextProvider.isComposerFocused() },
        traceRecorder: focusTraceRecorder,
        focusPresentationUpdater: { paneID, context in
          let tabID =
            context.workspaceTab?.id ?? workspaceRuntimeAccess.selectedTabStore.selectedTabID
          if let paneID {
            paneKeyboardFocusState.claim(paneID: paneID, tabID: tabID)
          } else {
            paneKeyboardFocusState.clear()
          }
          bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?
            .setKeyboardFocusedPaneContentID(paneID)
        },
        isPaneFocusRealized: { paneID, context in
          let paneKind =
            context.deliveryTargetPane?.id == paneID
            ? context.deliveryTargetPane?.kind
            : context.selectedPane?.id == paneID
              ? context.selectedPane?.kind
              : context.keyboardOwnerPane?.id == paneID
                ? context.keyboardOwnerPane?.kind
                : nil
          return paneKind?.isTerminalLike != true
            || terminalRuntimeRegistry.focusedPaneID == paneID
        },
        cancelPendingPaneFocus: {
          terminalRuntimeRegistry.cancelPendingFocus()
        }
      )
      terminalRuntimeRegistry.bindFocusRealizedHandler {
        [weak focusTransitionCoordinator]
        paneID, windowID in
        focusTransitionCoordinator?.realizePendingPaneFocus(paneID, windowID: windowID)
      }
      AppShellRouteContextProvider.focusTransitionCoordinator = focusTransitionCoordinator
      let controller = commandPaletteController(
        registry: registry,
        controllerBox: controllerBox,
        runtimeBox: runtimeBox,
        snippetsProvider: { runtimeBox.runtime?.snippets ?? initialSnippetState.snippets },
        fileSearchRuntimeStore: fileSearchRuntimeStore,
        usageScoreCache: usageScoreCache,
        recorder: recorder,
        focusTransitionCoordinator: focusTransitionCoordinator,
        focusTraceRecorder: focusTraceRecorder,
        traceDependencies: CommandPaletteTraceDependencies(
          commandRoutingRuntime: commandRoutingRuntime,
          activityEventStore: activityEventStore,
          runtimeTraceRecorder: runtimeTraceRecorder,
          postDispatchObserver: effectivePostDispatchObserver
        )
      )
      controllerBox.controller = controller
      usageScoreCache.onScoresChanged = { [weak controller] in
        controller?.refreshResultsIfOpen()
      }

      runtimeSpan.finish(status: .succeeded)
      let runtime = IbudoRuntime(
        configuration: configuration,
        database: database,
        activityEventStore: activityEventStore,
        runtimeTraceRecorder: runtimeTraceRecorder,
        commandRoutingRuntime: commandRoutingRuntime,
        workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
        workspaceStore: activeWorkspaceStore,
        workspaceRuntimeAccess: workspaceRuntimeAccess,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        terminalRuntimeBootstrap: terminalRuntimeBootstrap,
        terminalMetadataCoordinator: terminalMetadataCoordinator,
        terminalExitRouter: terminalExitRouter,
        bonsplitWorkspaceTabSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        filePreviewRuntimeStore: filePreviewRuntimeStore,
        fileTreeRuntimeStore: fileTreeRuntimeStore,
        fileSearchRuntimeStore: fileSearchRuntimeStore,
        gitFocusedRepoRuntimeStore: gitFocusedRepoRuntimeStore,
        fileWatchRefreshCoordinator: fileWatchRefreshCoordinator,
        browserRuntimeStore: browserRuntimeStore,
        browserExternalURLOpener: browserExternalURLOpener,
        snippetStore: snippetStore,
        snippetLoader: effectiveSnippetLoader,
        snippets: initialSnippetState.snippets,
        snippetsLoadState: initialSnippetState.loadState,
        actionDispatcher: actionDispatcher,
        localControlRuntimeIdentity: localControlRuntimeIdentity,
        localControlEndpoint: localControlEndpoint,
        localPortDiscoveryStore: localPortDiscoveryStore,
        commandUsageStore: usageStore,
        usageScoreCache: usageScoreCache,
        commandPaletteController: controller,
        focusTransitionCoordinator: focusTransitionCoordinator,
        sessionPersistenceCoordinator: initializedSessionPersistenceCoordinator,
        nvimRPCClient: nvimRPCClient,
        postDispatchObserver: effectivePostDispatchObserver,
        workspaceTabMutationObserver: effectiveWorkspaceTabMutationObserver,
        workspaceProjectionInvalidationObserver: workspaceProjectionInvalidationObserver,
        terminalContextProviderStore: TerminalContextProviderStore(),
        paneKeyboardFocusState: paneKeyboardFocusState,
        pendingBrowserWebViewFocusRequests: pendingBrowserWebViewFocusRequests,
        tmuxIdentityRegistry: tmuxIdentityRegistry,
        tmuxContextProvider: tmuxContextProvider,
        tmuxNow: tmuxNow,
        tmuxNavigationWait: tmuxNavigationWait
      )
      runtimeBox.runtime = runtime
      runtime.scheduleInitialSnippetsLoad()
      runtime.scheduleFilePreviewRuntimeReconcile()
      if workspaceLaunchState.didApplyRestoredState {
        runtime.restoreSelectedSessionFocus()
        runtime.scheduleFileTreeRuntimeReconcile()
      }
      runtime.scheduleGitFocusedRepoRuntimeReconcile()
      if workspaceLaunchState.didApplyRestoredState {
        initializedSessionPersistenceCoordinator.finishStartupPreservation()
      }
      return runtime
    } catch let cancellation as CancellationError {
      runtimeSpan.cancel()
      throw cancellation
    } catch {
      runtimeSpan.fail(error: error)
      throw error
    }
  }

  private static func startLocalControlEndpoint(
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    commandRoutingRuntime: CommandRoutingRuntime,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    postDispatchObserver: ActionPostDispatchObserver?,
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    nvimLifecycle: LocalControlNvimProviderLifecycle,
    tmuxLifecycle: LocalControlTmuxIdentityLifecycle,
    factory: LocalControlEndpointFactory
  ) -> LocalControlEndpointLifecycle? {
    let span = runtimeTraceRecorder.startSpan(
      name: "startup.local_control",
      category: .startup
    )
    do {
      let endpoint = try factory(
        identity,
        workspaceStore,
        commandRoutingRuntime,
        runtimeTraceRecorder,
        postDispatchObserver,
        terminalContextProviders,
        nvimLifecycle,
        tmuxLifecycle
      )
      span.finish(
        status: .succeeded,
        attributes: ["local_control.status": .string(endpoint == nil ? "disabled" : "started")]
      )
      return endpoint
    } catch {
      span.finish(
        status: .succeeded,
        attributes: [
          "local_control.status": .string("degraded"),
          "local_control.error": .string(String(describing: error)),
        ]
      )
      return nil
    }
  }

  fileprivate struct NvimOpenFileTarget {
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let paneID: PaneContentID
    let provider: NvimTerminalContextProviderSnapshot
  }

  fileprivate struct NvimTraceTarget {
    let recorder: NvimRuntimeTraceRecorder
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let paneID: PaneContentID
    let instanceID: String

    func recordOpenRequested(
      requestID: String,
      openMode: NvimOpenFileMode,
      capabilityNames: [NvimTerminalContextCapability]
    ) {
      recorder.recordOpenRequested(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        openMode: openMode,
        capabilityNames: capabilityNames
      )
    }

    func recordOpenSucceeded(requestID: String, openMode: NvimOpenFileMode) {
      recorder.recordOpenSucceeded(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        openMode: openMode
      )
    }

    func recordOpenFailed(
      requestID: String,
      openMode: NvimOpenFileMode?,
      controlErrorCode: String?,
      diagnosticCode: String?
    ) {
      recorder.recordOpenFailed(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        openMode: openMode,
        controlErrorCode: controlErrorCode,
        diagnosticCode: diagnosticCode
      )
    }

    func recordFilePreviewRequested(
      requestID: String,
      capabilityNames: [NvimTerminalContextCapability]
    ) {
      recorder.recordFilePreviewRequested(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        capabilityNames: capabilityNames
      )
    }

    func recordFilePreviewRejected(
      requestID: String,
      controlErrorCode: String?,
      diagnosticCode: String?
    ) {
      recorder.recordFilePreviewRejected(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        requestID: requestID,
        instanceID: instanceID,
        controlErrorCode: controlErrorCode,
        diagnosticCode: diagnosticCode
      )
    }

    func recordNavigationHandled(
      kind: NvimRPCNavigationKind, direction: ToolPaneNavigationDirection
    ) {
      recorder.recordNavigationHandled(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        instanceID: instanceID,
        requestID: kind.rawValue,
        direction: direction
      )
    }

    func recordNavigationEdge(kind: NvimRPCNavigationKind, direction: ToolPaneNavigationDirection) {
      recorder.recordNavigationEdge(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        instanceID: instanceID,
        requestID: kind.rawValue,
        direction: direction
      )
    }

    func recordNavigationFailed(kind: NvimRPCNavigationKind, direction: ToolPaneNavigationDirection)
    {
      recorder.recordNavigationFailed(
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        instanceID: instanceID,
        requestID: kind.rawValue,
        direction: direction
      )
    }
  }

  fileprivate enum NvimOpenFileTargetResolution {
    case success(NvimOpenFileTarget)
    case failure(ActionUnavailable)
  }

  private static func nvimOpenFileAvailability(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime
  ) -> ActionAvailability {
    switch nvimOpenFileTarget(
      paneID: nvimPayloadString("pane_id", in: request),
      context: context,
      runtime: runtime
    ) {
    case .success:
      return .available
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
  }

  private static func openFileInRegisteredNvim(
    _ request: NvimOpenFileRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime,
    rpcClient: any NvimRPCClient
  ) -> ActionDispatchResult {
    let location: LocalFileLocation
    do {
      location = try LocalFileLocation(path: request.path)
    } catch {
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "invalid_nvim_path")
      )
    }
    let target: NvimOpenFileTarget
    switch nvimOpenFileTarget(paneID: request.paneID, context: context, runtime: runtime) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
    let traceTarget = nvimTraceTarget(runtime: runtime, target: target)
    guard nvimSupportedOpenModes(for: target.provider).contains(request.mode) else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "invalid_request",
        diagnosticCode: "invalid_nvim_open_mode"
      )
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "invalid_nvim_open_mode")
      )
    }
    let policy = NvimTrustedFilePolicy(
      registeredCWD: target.provider.workingDirectory,
      acceptedWorkspaceRoots: context.repo.map { [$0.root] } ?? [],
      currentFilePath: target.provider.currentFilePath,
      bufferFilePaths: target.provider.bufferFilePaths
    )
    guard policy.accepts(location.path) else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "invalid_request",
        diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
      )
      return .failed(
        nvimActionFailure(
          "tool.nvim.open_file",
          diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
        )
      )
    }
    guard let rpcAddress = target.provider.rpcAddress, !rpcAddress.isEmpty else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue)
      )
    }
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.instanceMissing.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    traceTarget?.recordOpenRequested(
      requestID: "tool.nvim.open_file",
      openMode: request.mode,
      capabilityNames: target.provider.nvimCapabilities
    )
    let rpcRequest = NvimRPCOpenFileRequest(
      rpcAddress: rpcAddress,
      paneID: target.paneID,
      instanceID: instanceID,
      path: location.path,
      mode: request.mode
    )
    switch rpcClient.openFile(rpcRequest) {
    case .success:
      traceTarget?.recordOpenSucceeded(requestID: "tool.nvim.open_file", openMode: request.mode)
      return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
    case .failure(.timeout):
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "timeout",
        diagnosticCode: "nvim_rpc_timeout"
      )
      return .failed(
        nvimActionFailure("tool.nvim.open_file", diagnosticCode: "nvim_rpc_timeout")
      )
    case .failure(.unavailable):
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "control_unavailable",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue
      )
      return .unavailable(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.rpcUnavailable.rawValue)
      )
    case .failure(.rejected(let detail)):
      traceTarget?.recordOpenFailed(
        requestID: "tool.nvim.open_file",
        openMode: request.mode,
        controlErrorCode: "rejected",
        diagnosticCode: NvimTerminalContextDiagnosticCode.rpcRejected.rawValue
      )
      return .failed(
        nvimActionFailure(
          "tool.nvim.open_file",
          diagnosticCode: NvimTerminalContextDiagnosticCode.rpcRejected.rawValue,
          message: boundedNvimRejectionDetail(detail)
        )
      )
    }
  }

  private static func openFilePreviewFromRegisteredNvim(
    _ request: NvimOpenInIbudoRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime
  ) -> ActionDispatchResult {
    let location: LocalFileLocation
    do {
      location = try LocalFileLocation(path: request.path)
    } catch {
      return .failed(
        nvimActionFailure("tool.nvim.open_file_in_ibudo", diagnosticCode: "invalid_nvim_path")
      )
    }
    let target: NvimOpenFileTarget
    switch nvimOpenFileTarget(paneID: nil, context: context, runtime: runtime) {
    case .success(let resolvedTarget):
      target = resolvedTarget
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
    let traceTarget = nvimTraceTarget(runtime: runtime, target: target)
    let policy = NvimTrustedFilePolicy(
      registeredCWD: target.provider.workingDirectory,
      acceptedWorkspaceRoots: context.repo.map { [$0.root] } ?? [],
      currentFilePath: target.provider.currentFilePath,
      bufferFilePaths: target.provider.bufferFilePaths
    )
    guard policy.accepts(location.path) else {
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "invalid_request",
        diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
      )
      return .failed(
        nvimActionFailure(
          "tool.nvim.open_file_in_ibudo",
          diagnosticCode: NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue
        )
      )
    }
    traceTarget?.recordFilePreviewRequested(
      requestID: "tool.nvim.open_file_in_ibudo",
      capabilityNames: target.provider.nvimCapabilities
    )
    let previewRequest = ActionRequest(
      id: "file_preview.open",
      payload: ["path": .string(location.path)]
    )
    let result = runtime.actionDispatcher.dispatch(previewRequest, context: context)
    runtime.postDispatchObserver?(previewRequest, result)
    switch result {
    case .succeeded:
      return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
    case .unavailable(let unavailable):
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "control_unavailable",
        diagnosticCode: unavailable.diagnosticCode
      )
      return result
    case .failed(let failure):
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "failed",
        diagnosticCode: failure.diagnostic.diagnosticCode
      )
      return result
    case .requiresConfirmation:
      traceTarget?.recordFilePreviewRejected(
        requestID: "tool.nvim.open_file_in_ibudo",
        controlErrorCode: "confirmation_required",
        diagnosticCode: nil
      )
      return result
    }
  }

  fileprivate static func nvimOpenFileTarget(
    paneID requestedPaneID: String?,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime
  ) -> NvimOpenFileTargetResolution {
    let location: NvimOpenFileTargetLocation
    if let explicitPaneID = nvimExplicitTargetPaneID(requestedPaneID) {
      switch nvimExplicitTargetLocation(paneID: explicitPaneID, runtime: runtime) {
      case .success(let explicitLocation):
        location = explicitLocation
      case .failure(let unavailable):
        return .failure(unavailable)
      }
    } else {
      guard let paneID = nvimContextTargetPaneID(context: context) else {
        return .failure(
          nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
        )
      }
      guard nvimPaneKind(for: paneID, context: context) == .terminal else {
        return .failure(
          nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
        )
      }
      location = NvimOpenFileTargetLocation(
        workspaceID: context.workspace?.id ?? WorkspaceStore.defaultWorkspaceID,
        workspaceTabID: context.workspaceTab?.id ?? runtime.workspaceTabStore.selectedTabID,
        paneID: paneID
      )
    }
    let paneID = location.paneID
    let provider = runtime.terminalContextProviderSnapshot().nvimProvider(for: paneID)
    guard provider.status == .available else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    guard let instanceID = provider.instanceID, !instanceID.isEmpty else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    if let resolvedInstanceID = nvimResolvedInstanceID(for: paneID, context: context),
      resolvedInstanceID != instanceID
    {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    guard provider.lastSeenAt != nil, let staleAfter = provider.staleAfter else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceStale.rawValue))
    }
    guard Date().timeIntervalSince1970 <= staleAfter else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceStale.rawValue))
    }
    return .success(
      NvimOpenFileTarget(
        workspaceID: location.workspaceID,
        workspaceTabID: location.workspaceTabID,
        paneID: paneID,
        provider: provider
      ))
  }

  private struct NvimOpenFileTargetLocation {
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let paneID: PaneContentID
  }

  private enum NvimOpenFileTargetLocationResolution {
    case success(NvimOpenFileTargetLocation)
    case failure(ActionUnavailable)
  }

  private static func nvimExplicitTargetLocation(
    paneID: PaneContentID,
    runtime: IbudoRuntime
  ) -> NvimOpenFileTargetLocationResolution {
    guard
      let owner = runtime.paneOwner(for: paneID),
      let workspaceTabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == workspaceTabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      pane.kind == .terminal
    else {
      return .failure(
        nvimActionUnavailable(NvimTerminalContextDiagnosticCode.instanceMissing.rawValue)
      )
    }
    return .success(
      NvimOpenFileTargetLocation(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID
      ))
  }

  private static func nvimPaneKind(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> PaneKind? {
    if context.commandDeliveryTargetPane?.id == paneID {
      return context.commandDeliveryTargetPane?.kind
    }
    if context.lastTerminalLikePane?.id == paneID {
      return .terminal
    }
    return nil
  }

  private static func nvimSupportedOpenModes(
    for provider: NvimTerminalContextProviderSnapshot
  ) -> [NvimOpenFileMode] {
    if !provider.supportedOpenModes.isEmpty {
      return provider.supportedOpenModes
    }
    return provider.nvimCapabilities.compactMap(nvimOpenFileMode(for:))
  }

  private static func nvimOpenFileMode(
    for capability: NvimTerminalContextCapability
  ) -> NvimOpenFileMode? {
    switch capability {
    case .openFileInCurrentWindow:
      return .currentWindow
    case .openFileInVerticalSplit:
      return .verticalSplit
    case .openFileInHorizontalSplit:
      return .horizontalSplit
    case .tryMove, .focusEdge:
      return nil
    }
  }

  private static func nvimPayloadString(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key] else {
      return nil
    }
    return value
  }

  private static func nvimExplicitTargetPaneID(_ requestedPaneID: String?) -> PaneContentID? {
    if let requestedPaneID, !requestedPaneID.isEmpty {
      return PaneContentID(requestedPaneID)
    }
    return nil
  }

  private static func nvimContextTargetPaneID(
    context: ActionContextSnapshot
  ) -> PaneContentID? {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind.isTerminalLike
    {
      return deliveryTargetPane.id
    }
    return context.lastTerminalLikePane?.id
  }

  fileprivate static func nvimTraceTarget(
    runtime: IbudoRuntime,
    target: NvimOpenFileTarget
  ) -> NvimTraceTarget? {
    guard let instanceID = target.provider.instanceID, !instanceID.isEmpty else {
      return nil
    }
    return NvimTraceTarget(
      recorder: NvimRuntimeTraceRecorder(runtimeTraceRecorder: runtime.runtimeTraceRecorder),
      workspaceID: target.workspaceID,
      workspaceTabID: target.workspaceTabID,
      paneID: target.paneID,
      instanceID: instanceID
    )
  }

  fileprivate static func nvimResolvedInstanceID(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> String? {
    if context.commandDeliveryTargetPane?.id == paneID {
      return context.commandDeliveryTargetPane?.resolvedTerminalContext?.nvim.instanceID
    }
    if context.lastTerminalLikePane?.id == paneID {
      return context.lastTerminalLikePane?.resolvedTerminalContext?.nvim.instanceID
    }
    return nil
  }

  fileprivate static func resolvedTmuxContext(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> TmuxTerminalContextProviderSnapshot? {
    if context.commandDeliveryTargetPane?.id == paneID {
      return context.commandDeliveryTargetPane?.resolvedTerminalContext?.tmux
    }
    if context.lastTerminalLikePane?.id == paneID {
      return context.lastTerminalLikePane?.resolvedTerminalContext?.tmux
    }
    return nil
  }

  fileprivate static func isRegisteredTmuxContext(
    _ provider: TmuxTerminalContextProviderSnapshot
  ) -> Bool {
    provider.status != .notRegistered && provider.status != .notApplicable
  }

  fileprivate static func isNvimCommand(_ command: String) -> Bool {
    let executable = URL(fileURLWithPath: command).lastPathComponent.lowercased()
    return executable == "nvim" || executable.hasPrefix("nvim-")
  }

  nonisolated private static func nvimActionUnavailable(_ diagnosticCode: String)
    -> ActionUnavailable
  {
    ActionUnavailable(reason: nvimDiagnosticMessage(diagnosticCode), diagnosticCode: diagnosticCode)
  }

  nonisolated private static func nvimActionFailure(
    _ actionID: ActionID,
    diagnosticCode: String,
    message: String? = nil
  ) -> ActionDispatchFailure {
    let message = message ?? nvimDiagnosticMessage(diagnosticCode)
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

  nonisolated fileprivate static func inputKeyDeliveryFailure(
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

  nonisolated fileprivate static func tmuxActionUnavailable(_ diagnosticCode: String)
    -> ActionUnavailable
  {
    ActionUnavailable(reason: tmuxDiagnosticMessage(diagnosticCode), diagnosticCode: diagnosticCode)
  }

  nonisolated fileprivate static func tmuxActionFailure(
    _ actionID: ActionID,
    diagnosticCode: String,
    message: String? = nil
  ) -> ActionDispatchFailure {
    let message = message ?? tmuxDiagnosticMessage(diagnosticCode)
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

  nonisolated private static func tmuxDiagnosticMessage(_ diagnosticCode: String) -> String {
    switch diagnosticCode {
    case "tmux_runtime_missing":
      return "Tmux runtime is not available."
    case "tmux_off_main_thread":
      return "Tmux action was invoked off the main thread."
    default:
      return "Tmux action failed."
    }
  }

  nonisolated private static func nvimDiagnosticMessage(_ diagnosticCode: String) -> String {
    switch diagnosticCode {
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

  nonisolated private static func boundedNvimRejectionDetail(_ detail: String) -> String {
    guard let bounded = LocalControlErrorDetail.bound(detail), !bounded.isEmpty else {
      return nvimDiagnosticMessage(NvimTerminalContextDiagnosticCode.rpcRejected.rawValue)
    }
    return bounded
  }

  private static func recordLocalControlContextMutationIfNeeded(
    request: ActionRequest,
    result: ActionDispatchResult,
    registry: ActionRegistry,
    isDurableSessionAction: (ActionID) -> Bool,
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore
  ) {
    guard case .succeeded(let receipt) = result else {
      return
    }
    guard
      isDurableSessionAction(receipt.actionID)
        || actionMutatesSession(receipt.actionID, registry: registry)
    else {
      return
    }
    identity.recordContextMutation(from: workspaceStore)
  }

  private static func recordLocalControlWorkspaceTabMutationIfNeeded(
    _ notification: WorkspaceTabStoreMutationNotification,
    registry: ActionRegistry,
    isDurableSessionAction: (ActionID) -> Bool,
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore
  ) {
    guard case .succeeded(let receipt) = notification.result else {
      return
    }
    guard
      notification.persistsSession
        || isDurableSessionAction(receipt.actionID)
        || actionMutatesSession(receipt.actionID, registry: registry)
    else {
      return
    }
    identity.recordContextMutation(from: workspaceStore)
  }

  private static func actionMutatesSession(
    _ actionID: ActionID,
    registry: ActionRegistry
  ) -> Bool {
    registry.descriptor(for: actionID)?.sideEffects.contains(.mutatesSession) == true
  }

  private static func shouldReconcileFileWatchSubscriptionsAfterDispatch(
    _ actionID: ActionID
  ) -> Bool {
    switch actionID {
    case "pane.focus",
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
      "pane.focus_in_slot",
      "pane.close",
      "pane.move_to_tab",
      "pane.split_down",
      "pane.split_right",
      "pane.swap",
      "pane.move_focus",
      "pane.goto",
      "pane.go_back",
      "pane.go_forward",
      "pane.go_up",
      "pane.go_down",
      "pane.go_left",
      "pane.go_right",
      "pane.toggle_maximize",
      "pane.unmaximize",
      "pane.arrange_grid",
      "pane.arrange_horizontal",
      "pane.arrange_vertical",
      "pane.arrange_evenly",
      "pane.balance",
      "file_tree.open_preview",
      "file_preview.open",
      "file_preview.refresh":
      return true
    case "workspace_tab.create",
      "workspace_tab.select",
      "workspace_tab.close",
      "workspace_tab.toggle_files_sidebar",
      "workspace_tab.toggle_snippets_sidebar",
      "workspace_tab.toggle_git_sidebar",
      "workspace_tab.goto":
      return true
    default:
      return false
    }
  }

  private static func defaultLocalControlEndpointFactory(
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    commandRoutingRuntime: CommandRoutingRuntime,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    postDispatchObserver: ActionPostDispatchObserver?,
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    nvimLifecycle: LocalControlNvimProviderLifecycle,
    tmuxLifecycle: LocalControlTmuxIdentityLifecycle
  ) throws -> LocalControlEndpointLifecycle? {
    let store = LocalControlDiscoveryStore()
    return try LocalControlEndpointRuntime.start(
      store: store,
      identity: identity,
      workspaceStore: workspaceStore,
      dispatcher: commandRoutingRuntime.dispatcher,
      runtimeTraceRecorder: runtimeTraceRecorder,
      bundleID: Bundle.main.bundleIdentifier ?? "com.ibudo.app",
      pid: getpid(),
      capabilities: LocalControlActionAllowlist.endpointCapabilityStrings,
      actions: LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue),
      terminalContextProviders: terminalContextProviders,
      nvimLifecycle: nvimLifecycle,
      tmuxLifecycle: tmuxLifecycle,
      contextPreflight: tmuxLifecycle.contextPreflight,
      runAction: { request, context, _ in
        CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
          request,
          context: context,
          runtime: commandRoutingRuntime,
          source: "local_control",
          tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtimeTraceRecorder),
          confirmAction: { _, _, _ in false },
          postDispatchObserver: postDispatchObserver
        )
      }
    )
  }

  private static func defaultRuntimeTraceRecorder() -> RuntimeTraceRecorder {
    return RuntimeTraceRecorder(
      writer: RuntimeTraceFileWriter(
        traceURL: AppDiagnosticsBootstrap.runtimeTraceURL()
      ))
  }

  private static func workspaceStoreLaunchState(
    restorePlan: SessionRestorePlan?,
    workspaceIDGenerator: WorkspaceIDGenerator,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator,
    defaultTerminalCWD: String,
    workspaceTabLifecycleRecorder: WorkspaceTabTraceRecorder,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) -> WorkspaceStoreLaunchState {
    guard
      let restoredState = restoredWorkspaceStoreLaunchState(
        restorePlan: restorePlan,
        workspaceIDGenerator: workspaceIDGenerator,
        workspaceTabIDGenerator: workspaceTabIDGenerator,
        defaultTerminalCWD: defaultTerminalCWD,
        workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
    else {
      return WorkspaceStoreLaunchState(
        workspaceStore: WorkspaceStore(
          idGenerator: workspaceIDGenerator,
          tabIDGenerator: workspaceTabIDGenerator,
          defaultTerminalCWD: defaultTerminalCWD,
          lifecycleRecorder: workspaceTabLifecycleRecorder,
          workspaceLifecycleRecorder: workspaceTabLifecycleRecorder,
          paneLifecycleRecorder: workspaceTabLifecycleRecorder
        ),
        initialTerminalLaunchMode: .freshRuntime,
        didApplyRestoredState: false
      )
    }
    return restoredState
  }

  private static func startupRestoreApplicationState(
    for restorePlan: SessionRestorePlan?
  ) -> StartupRestoreApplicationState {
    let preservesSavedRows = restorePlan?.preservesExistingRowsOnFreshStartup == true
    return StartupRestoreApplicationState(
      appliesRestore: restorePlan?.containsRestorableStructure == true && preservesSavedRows,
      preservesSavedRows: preservesSavedRows
    )
  }

  private static func restoredWorkspaceStoreLaunchState(
    restorePlan: SessionRestorePlan?,
    workspaceIDGenerator: WorkspaceIDGenerator,
    workspaceTabIDGenerator: WorkspaceTabIDGenerator,
    defaultTerminalCWD: String,
    workspaceTabLifecycleRecorder: WorkspaceTabTraceRecorder,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) -> WorkspaceStoreLaunchState? {
    guard let restorePlan, restorePlan.containsRestorableStructure else {
      return nil
    }
    guard let selectedWorkspaceID = restorePlan.selectedWorkspaceID else {
      recordRestoreApplyFailure(
        reason: "missing_selected_workspace",
        restorePlan: restorePlan,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
      return nil
    }
    guard let restoredWorkspaces = restoredWorkspaceRecords(from: restorePlan) else {
      recordRestoreApplyFailure(
        reason: "invalid_restored_workspace_records",
        restorePlan: restorePlan,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
      return nil
    }
    guard restoredWorkspaces.contains(where: { $0.id == selectedWorkspaceID }) else {
      recordRestoreApplyFailure(
        reason: "missing_selected_workspace",
        restorePlan: restorePlan,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore
      )
      return nil
    }
    recordRestoreApply(
      restorePlan: restorePlan,
      restoredWorkspaces: restoredWorkspaces,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore
    )

    let launchMode: ExistingTerminalLaunchMode =
      restorePlan.mode == .restored ? .deferRestoredSession : .freshRuntime
    return WorkspaceStoreLaunchState(
      workspaceStore: WorkspaceStore(
        restoredWorkspaces: restoredWorkspaces,
        selectedWorkspaceID: selectedWorkspaceID,
        idGenerator: workspaceIDGenerator,
        tabIDGenerator: workspaceTabIDGenerator,
        defaultTerminalCWD: defaultTerminalCWD,
        lifecycleRecorder: workspaceTabLifecycleRecorder,
        workspaceLifecycleRecorder: workspaceTabLifecycleRecorder,
        paneLifecycleRecorder: workspaceTabLifecycleRecorder
      ),
      initialTerminalLaunchMode: launchMode,
      didApplyRestoredState: true
    )
  }

  private static func restoredWorkspaceRecords(
    from restorePlan: SessionRestorePlan
  ) -> [RestoredWorkspaceRecord]? {
    let records = restorePlan.workspaces.compactMap(restoredWorkspaceRecord)
    guard records.count == restorePlan.workspaces.count, !records.isEmpty else {
      return nil
    }
    return records
  }

  private static func restoredWorkspaceRecord(
    from workspace: RestoredSessionWorkspace
  ) -> RestoredWorkspaceRecord? {
    guard let selectedTabID = workspace.selectedTabID ?? workspace.tabs.first?.id else {
      return nil
    }
    return RestoredWorkspaceRecord(
      id: workspace.id,
      displayIndex: workspace.displayIndex,
      name: workspace.name,
      isDefault: workspace.isDefault,
      selectedTabID: selectedTabID,
      tabs: workspace.tabs,
      createdAt: workspace.createdAt,
      updatedAt: workspace.updatedAt
    )
  }

  private static func recordRestoreApplyFailure(
    reason: String,
    restorePlan: SessionRestorePlan,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: "storage.session.restore_apply_failed",
      category: .startup,
      attributes: [
        "diagnostic.code": .string("session_restore_apply_failed"),
        "diagnostic.reason": .string(reason),
        "restore.mode": .string(traceModeName(restorePlan.mode)),
        "selected_workspace_id": restorePlan.selectedWorkspaceID.map { .string($0.rawValue) }
          ?? .null,
      ]
    )
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .storage,
        eventType: "storage.session.restore_apply.failed",
        severity: .error,
        status: .failed,
        summary: "Session restore application failed",
        diagnosticCode: reason,
        recovery: .retryable,
        context: ActivityEventContext(
          workspaceID: restorePlan.selectedWorkspaceID,
          scopeType: .app,
          scopeID: "session_restore"
        ),
        traceID: span.context.traceID,
        spanID: span.context.spanID
      )
    )
    span.fail(error: SessionRestoreApplyFailure(reason: reason))
  }

  private static func recordRestoreApply(
    restorePlan: SessionRestorePlan,
    restoredWorkspaces: [RestoredWorkspaceRecord],
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) {
    let workspaceTabs = restoredWorkspaces.flatMap(\.tabs)
    let paneCount = workspaceTabs.flatMap(\.paneContents).count
    let span = runtimeTraceRecorder.startSpan(
      name: "storage.session.restore_apply",
      category: .startup,
      attributes: [
        "session.restore_mode": .string(traceModeName(restorePlan.mode)),
        "session.selected_workspace_id": restorePlan.selectedWorkspaceID.map {
          .string($0.rawValue)
        } ?? .null,
        "session.workspace_count": .number(Double(restoredWorkspaces.count)),
        "session.workspace_tab_count": .number(Double(workspaceTabs.count)),
        "session.pane_count": .number(Double(paneCount)),
        "session.restored_terminal_count": .number(
          Double(restorePlan.restoredTerminalPaneIDs.count)
        ),
        "session.restored_ssh_terminal_count": .number(
          Double(restorePlan.restoredSSHTerminalPaneIDs.count)
        ),
      ]
    )
    span.finish(status: .succeeded)
    recordSSHRestoreContextWarnings(
      restorePlan.warnings,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore
    )
  }

  private static func recordSSHRestoreContextWarnings(
    _ warnings: [SessionRestoreWarning],
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) {
    for warning in warnings where isSSHRestoreContextWarning(warning) {
      let paneID = warning.recordID.map { PaneContentID($0) }
      let paneContentIDAttribute: RuntimeTraceAttributeValue =
        paneID.map { .string($0.rawValue) } ?? .null
      let span = runtimeTraceRecorder.startSpan(
        name: "ssh.restore.context_invalid",
        category: .startup,
        attributes: [
          "diagnostic.code": .string(warning.code),
          "pane_content_id": paneContentIDAttribute,
        ]
      )
      _ = try? activityEventStore.append(
        ActivityEventDraft(
          category: .ssh,
          eventType: "ssh.restore.context.invalid",
          severity: .warning,
          status: .failed,
          summary: "Restored SSH context was invalid",
          diagnosticCode: warning.code,
          recovery: .retryable,
          context: ActivityEventContext(
            paneID: paneID,
            paneKind: .sshTerminal,
            scopeType: .pane,
            scopeID: paneID?.rawValue
          ),
          traceID: span.context.traceID,
          spanID: span.context.spanID
        )
      )
      span.finish(status: RuntimeTraceStatus.failed)
    }
  }

  private static func isSSHRestoreContextWarning(_ warning: SessionRestoreWarning) -> Bool {
    warning.code == "missing_ssh_terminal_context"
      || warning.code == "invalid_ssh_terminal_context"
  }

  private static func traceModeName(_ mode: SessionRestoreMode) -> String {
    switch mode {
    case .restored:
      return "restored"
    case .emptyDefault:
      return "emptyDefault"
    case .disabled:
      return "disabled"
    case .recoveredDefault:
      return "recoveredDefault"
    }
  }

  nonisolated private static func sessionRestoreResetFailure(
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

  private static func recordTerminalCWDWarning(
    _ warning: TerminalCWDResolutionWarning,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: "terminal.cwd.invalid_fallback",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(warning.workspaceTabID.rawValue),
        "pane_content_id": .string(warning.paneContentID.rawValue),
        "diagnostic.code": .string(warning.diagnosticCode),
      ]
    )
    span.finish(status: .succeeded)
  }

  private static func usageScoreCache(
    usageStore: CommandUsageStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    usageScores: (@Sendable () throws -> [ActionID: Int])?
  ) -> CommandUsageScoreCache {
    let loadUsageScores =
      usageScores ?? {
        try usageStore.frecencyScores()
      }
    return CommandUsageScoreCache(
      loadScores: loadUsageScores,
      recordUse: { actionID in
        try runtimeTraceRecorder.withSpan(
          name: "storage.command_usage.record_use",
          category: .storage,
          attributes: [
            "action.id": .string(actionID.rawValue)
          ]
        ) {
          try usageStore.recordUse(actionID: actionID)
        }
      }
    )
  }

  private static func defaultSnippetLoader(from store: SnippetStore) -> SnippetRuntimeLoader {
    {
      try store.listSnippets()
    }
  }

  private static func defaultLocalFilePreviewChooser(
    initialDirectory: URL?
  ) -> LocalFilePreviewChooserResult {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = initialDirectory
    guard panel.runModal() == .OK else {
      return .cancelled
    }
    guard let url = panel.url else {
      return .cancelled
    }
    do {
      return .selected(try LocalFileLocation(path: url.path))
    } catch {
      return .failed(
        ActionDispatchFailure(
          message: "Selected file preview location is invalid.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "file_preview.choose_local_file",
            domain: .fileTree,
            severity: .error,
            recovery: .needsUserAction,
            message: "Selected file preview location is invalid.",
            diagnosticCode: "invalid_file_preview_location"
          )
        ))
    }
  }

  static func defaultSSHImportConfigChooser() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".ssh", isDirectory: true)
    panel.nameFieldStringValue = "config"
    guard panel.runModal() == .OK else { return nil }
    return panel.url
  }

  nonisolated static func isMainWindowSSHImportContext(_ context: ActionContextSnapshot) -> Bool {
    guard let focusedWindowID = context.focusedWindowID else { return false }
    return focusedWindowID == "main-window" || Int(focusedWindowID) != nil
  }

  nonisolated static func makeSSHImportConfirmation(store: SSHProfileStore)
    -> SSHImportProfileConfirmation
  {
    { profiles in
      guard !profiles.isEmpty else { return .succeeded(importedCount: 0) }
      let work = Task.detached(priority: nil) {
        try Task.checkCancellation()
        return try store.insertImportedCandidates(profiles)
      }
      do {
        let imported = try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
        }
        return .succeeded(importedCount: imported.count)
      } catch is CancellationError {
        return .cancelled
      } catch {
        return .failure(.confirmationFailed)
      }
    }
  }

  static func recordSSHImportDiagnostic(
    _ diagnostic: SSHImportDiagnostic,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) {
    let projection = sshImportDiagnosticProjection(diagnostic)
    let span = runtimeTraceRecorder.startSpan(
      name: "ssh.import", category: .action, attributes: projection.traceAttributes)
    span.finish(
      status: diagnostic.result == "failed"
        ? .failed
        : diagnostic.result == "cancelled" ? .cancelled : .succeeded)
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .ssh, eventType: "ssh.import",
        severity: diagnostic.result == "failed" ? .error : .info,
        status: diagnostic.result == "failed"
          ? .failed
          : diagnostic.result == "cancelled" ? .blocked : .succeeded,
        summary: "OpenSSH config import \(diagnostic.result).",
        actionID: "ssh.import_openssh_config",
        diagnosticCode: diagnostic.boundedErrorCode?.rawValue,
        context: ActivityEventContext(
          scopeType: .action, scopeID: "ssh.import_openssh_config"),
        metadata: projection.activityMetadata))
  }

  private static func sshImportDiagnosticProjection(_ diagnostic: SSHImportDiagnostic) -> (
    traceAttributes: [String: RuntimeTraceAttributeValue],
    activityMetadata: [String: ActivityMetadataValue]
  ) {
    let strings: [String: String?] = [
      "operation": diagnostic.operation, "result": diagnostic.result,
      "duration_bucket": diagnostic.durationBucket,
      "bounded_error_code": diagnostic.boundedErrorCode?.rawValue,
    ]
    let counts = [
      "accepted_count": diagnostic.acceptedCount, "warned_count": diagnostic.warnedCount,
      "rejected_count": diagnostic.rejectedCount, "selected_count": diagnostic.selectedCount,
      "source_file_count": diagnostic.sourceFileCount,
    ]
    var trace: [String: RuntimeTraceAttributeValue] = [:]
    var activity: [String: ActivityMetadataValue] = [:]
    for (key, value) in strings {
      trace[key] = value.map(RuntimeTraceAttributeValue.string) ?? .null
      activity[key] = value.map(ActivityMetadataValue.string) ?? .null
    }
    for (key, value) in counts {
      trace[key] = .number(Double(value))
      activity[key] = .number(Double(value))
    }
    return (trace, activity)
  }

  private static func handleFilePreviewCreateResult(
    _ result: WorkspaceTabLocalFilePreviewCreateResult,
    runtimeStore: FilePreviewRuntimeStore,
    workspaceStore: WorkspaceStore,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> FilePreviewActionResult {
    switch result {
    case .created(let paneID):
      recordFilePreviewPaneEvent(
        "file.preview.open", paneID: paneID, runtimeTraceRecorder: runtimeTraceRecorder)
      scheduleFilePreviewReconcile(runtimeStore: runtimeStore, workspaceStore: workspaceStore)
      return .succeeded
    case .focusedExisting(let paneID):
      recordFilePreviewPaneEvent(
        "file.preview.focus_existing", paneID: paneID, runtimeTraceRecorder: runtimeTraceRecorder)
      scheduleFilePreviewReconcile(runtimeStore: runtimeStore, workspaceStore: workspaceStore)
      return .succeeded
    case .tabNotFound:
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab is no longer available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    case .invalidContext:
      return .unavailable(
        ActionUnavailable(
          reason: "File preview context is invalid.",
          diagnosticCode: "invalid_file_preview_context"
        ))
    case .layoutRejected(let reason):
      return .unavailable(
        ActionUnavailable(
          reason: "File preview pane layout was rejected.",
          diagnosticCode: reason
        ))
    }
  }

  private static func scheduleFilePreviewReconcile(
    runtimeStore: FilePreviewRuntimeStore,
    workspaceStore: WorkspaceStore
  ) {
    Task { @MainActor in
      await runtimeStore.reconcile(
        workspaces: workspaceStore.workspaces.map {
          FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
        }
      )
    }
  }

  private static func recordFilePreviewPaneEvent(
    _ name: String,
    paneID: PaneContentID,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: ["pane.id": .string(paneID.rawValue)]
    ).finish(status: .succeeded)
  }

  private static func recordBrowserRuntimeTraceEvent(
    _ event: BrowserRuntimeTraceEvent,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "browser.pane_content_id": .string(event.paneContentID.rawValue),
      "browser.profile_id": .string(event.profileID.rawValue),
    ]
    if let scheme = event.scheme {
      attributes["browser.url.scheme"] = .string(scheme)
    }
    if let host = event.host {
      attributes["browser.url.host"] = .string(host)
    }
    if let classification = event.classification {
      attributes["browser.url.classification"] = .string(classification.rawValue)
    }
    if let failureCode = event.failureCode {
      attributes["browser.failure_code"] = .string(failureCode)
    }

    runtimeTraceRecorder.startSpan(
      name: event.name.rawValue,
      category: .paneLifecycle,
      attributes: attributes
    ).finish(status: .succeeded)
  }

  private static func liveBrowserPaneContentIDs(in workspaceStore: WorkspaceStore)
    -> Set<PaneContentID>
  {
    Set(
      workspaceStore.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            pane.kind == .browser ? pane.id : nil
          }
        }
      }
    )
  }

  private static func restoredBrowserRuntimeRequests(
    in workspaces: [RestoredWorkspaceRecord]
  ) -> [BrowserRuntimeRequest] {
    workspaces.flatMap(\.tabs).flatMap(\.paneContents).compactMap { pane in
      guard pane.kind == .browser else {
        return nil
      }
      return BrowserRuntimeRequest(
        paneContentID: pane.id,
        context: pane.browserContext ?? BrowserPaneContext()
      )
    }
  }

  private static func localFilePreviewPathIsDirectory(_ path: String) -> Bool {
    var isDirectory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return false
    }
    return isDirectory.boolValue
  }

  private static func filePreviewActionResult(from result: ActionDispatchResult)
    -> FilePreviewActionResult
  {
    switch result {
    case .succeeded:
      return .succeeded
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    case .requiresConfirmation:
      return .unavailable(
        ActionUnavailable(
          reason: "File preview action requires confirmation.",
          diagnosticCode: "file_preview_confirmation_required"
        ))
    }
  }

  nonisolated private static func snippetPasteResult(
    from result: TerminalPasteDeliveryResult
  ) -> SnippetTerminalPasteResult {
    switch result {
    case .delivered:
      return .succeeded
    case .unavailable(_, let reason, let diagnosticCode):
      return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
    case .failed(_, let message, let diagnosticCode):
      return .failed(
        ActionDispatchFailure(
          message: message,
          diagnostic: ActionDispatchDiagnostic(
            actionID: "snippet.paste",
            domain: .terminal,
            severity: .error,
            recovery: .retryable,
            message: message,
            diagnosticCode: diagnosticCode
          )
        ))
    }
  }

  @MainActor
  fileprivate static func refreshCommandPaletteResultsIfOpen(
    controller: CommandPaletteController?,
    replacementContext: @MainActor (String?) -> ActionContextSnapshot
  ) {
    guard let controller, controller.isOpen else {
      return
    }
    controller.refreshResultsIfOpen(
      replacingContext: replacementContext(controller.openedContext?.focusedWindowID)
    )
  }

  private static func defaultShellActions(
    controllerBox: CommandPaletteControllerBox,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    copyToPasteboard: @escaping @Sendable (String) -> Void,
    needsCwdSensitiveContextPreflight:
      @escaping @MainActor @Sendable (
        ActionContextSnapshot
      ) -> Bool = { _ in false },
    cwdSensitiveContext:
      @escaping @MainActor @Sendable (ActionContextSnapshot) async ->
      ActionContextSnapshot = { context in context },
    cwdSensitiveWorkStarted: @escaping @MainActor @Sendable () -> Void = {},
    cwdSensitiveWorkFinished: @escaping @MainActor @Sendable () -> Void = {}
  ) -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { context in
        if Self.shouldPreflightCwdSensitiveContext(
          context,
          needsCwdSensitiveContextPreflight: needsCwdSensitiveContextPreflight
        ) {
          runOnMainActor(cwdSensitiveWorkStarted)
          Task { @MainActor in
            let context = await cwdSensitiveContext(context)
            let span = runtimeTraceRecorder.startSpan(
              name: "palette.open",
              category: .action,
              attributes: contextAttributes(for: context)
            )
            controllerBox.controller?.open(context: context)
            span.finish(status: .succeeded)
            cwdSensitiveWorkFinished()
          }
        } else {
          let span = runtimeTraceRecorder.startSpan(
            name: "palette.open",
            category: .action,
            attributes: contextAttributes(for: context)
          )
          runOnMainActor { controllerBox.controller?.open(context: context) }
          span.finish(status: .succeeded)
        }
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { context in
        if Self.shouldPreflightCwdSensitiveContext(
          context,
          needsCwdSensitiveContextPreflight: needsCwdSensitiveContextPreflight
        ) {
          runOnMainActor(cwdSensitiveWorkStarted)
          Task { @MainActor in
            let context = await cwdSensitiveContext(context)
            copyToPasteboard(ShellActionContextFormatter.format(context))
            cwdSensitiveWorkFinished()
          }
        } else {
          let text = ShellActionContextFormatter.format(context)
          runOnMainActor { copyToPasteboard(text) }
        }
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    )
  }

  private nonisolated static func shouldPreflightCwdSensitiveContext(
    _ context: ActionContextSnapshot,
    needsCwdSensitiveContextPreflight:
      @escaping @MainActor @Sendable (
        ActionContextSnapshot
      ) -> Bool
  ) -> Bool {
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        needsCwdSensitiveContextPreflight(context)
      }
    } else {
      true
    }
  }

  private static func commandPaletteController(
    registry: ActionRegistry,
    controllerBox: CommandPaletteControllerBox,
    runtimeBox: IbudoRuntimeBox,
    snippetsProvider: @escaping @MainActor () -> [Snippet],
    fileSearchRuntimeStore: FileSearchRuntimeStore,
    usageScoreCache: CommandUsageScoreCache,
    recorder: AppLifecycleRecording,
    focusTransitionCoordinator: FocusTransitionCoordinator,
    focusTraceRecorder: FocusTransitionTraceRecorder,
    traceDependencies: CommandPaletteTraceDependencies
  ) -> CommandPaletteController {
    let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability =
      { request, context in
        traceDependencies.commandRoutingRuntime.dispatcher.availability(request, context: context)
      }

    let source = ActionRootSearchSource(
      registry: registry,
      shortcutLabel: shortcutLabelLookup(
        from: traceDependencies.commandRoutingRuntime.shortcutMap
      ),
      availability: availability
    )
    let tmuxSource = TmuxRootSearchSource()
    let engine = RootSearchEngine()
    return CommandPaletteController(
      searchRows: { query in
        let span = traceDependencies.runtimeTraceRecorder.startSpan(
          name: "palette.search",
          category: .action,
          attributes: [
            "query.length": .number(Double(query.rawValue.count))
          ]
        )
        let capturedContext = controllerBox.controller?.openedContext ?? ActionContextSnapshot()
        let context = RootSearchContext(
          capturedActionContext: capturedContext,
          activeContexts: CommandPaletteSurfaceContextDeriver.activeContexts(
            capturedOwner: controllerBox.controller?.openedCapturedOwner,
            context: capturedContext
          ),
          paletteOpen: controllerBox.controller?.isOpen == true
        )
        usageScoreCache.warmIfNeeded()
        let scores = usageScoreCache.scores
        let fileRows: [RootSearchRow]
        if query.rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          fileRows = []
        } else if let tabID = capturedContext.workspaceTab?.id,
          let candidates = fileSearchRuntimeStore.currentRootSearchCandidates(
            for: tabID,
            matching: query.rawValue
          )
        {
          fileRows = FileSearchRootSearchSource(root: candidates.root, records: candidates.records)
            .rows(context: context)
        } else {
          fileRows = []
        }
        let rows =
          source.rows(context: context)
          + tmuxSource.rows(context: context)
          + SnippetRootSearchSource(snippets: snippetsProvider()).rows(context: context)
          + fileRows
        let sections = engine.search(query, rows: rows, usage: scores, context: context, limit: 50)
          .sections
        let rowCount = sections.reduce(0) { count, section in
          count + section.rows.count
        }
        span.finish(
          status: .succeeded,
          attributes: [
            "palette.section_count": .number(Double(sections.count)),
            "palette.row_count": .number(Double(rowCount)),
          ]
        )
        return sections
      },
      dispatchWithConfirmation: { request, context, confirmation in
        let selectionSpan = traceDependencies.runtimeTraceRecorder.startSpan(
          name: "palette.dispatch_selected",
          category: .action,
          attributes: [
            "action.id": .string(request.id.rawValue)
          ]
        )
        let traceContext = ActionDispatchTraceContext(
          runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
          recorder: recorder,
          appendActivity: { result, request, context, traceContext in
            recordUserDispatchOutcome(
              result,
              request: request,
              context: context,
              traceContext: traceContext,
              sinks: UserDispatchOutcomeSinks(
                activityEventStore: traceDependencies.activityEventStore,
                runtimeTraceRecorder: traceDependencies.runtimeTraceRecorder,
                lifecycleRecorder: recorder
              )
            )
          }
        )

        let result = traceDependencies.commandRoutingRuntime
          .dispatchSuppressingActionMediatedObservations(request) {
            dispatchWithTrace(
              request,
              context: context,
              runtime: traceDependencies.commandRoutingRuntime,
              source: "command_palette",
              confirmation: confirmation,
              tracing: traceContext
            )
          }
        traceDependencies.postDispatchObserver?(request, result)
        selectionSpan.finish(
          status: traceStatus(for: result),
          attributes: traceAttributes(for: result)
        )
        return result
      },
      needsDispatchContextPreflight: { request, context in
        runtimeBox.runtime?.needsTmuxPaletteDispatchContextPreflight(
          for: request,
          context: context
        ) ?? false
      },
      dispatchContextPreflight: { _, context in
        guard let runtime = runtimeBox.runtime else {
          return context
        }
        return await runtime.contextForCwdSensitiveAction(from: context)
      },
      confirmAction: { prompt, _, _ in
        confirmAction(prompt)
      },
      focusCoordinator: focusTransitionCoordinator,
      currentFocusWindow: { NSApp.keyWindow ?? NSApp.mainWindow },
      focusTraceRecorder: focusTraceRecorder,
      recordUsage: { actionID in
        usageScoreCache.record(actionID)
      }
    )
  }

  static func confirmAction(_ prompt: ActionConfirmationPrompt) -> Bool {
    let alert = NSAlert()
    alert.messageText = prompt.title
    alert.informativeText = prompt.message
    alert.alertStyle = prompt.destructive ? .warning : .informational
    alert.addButton(withTitle: "Confirm")
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
  }

  private static func recordLocalFilePreviewChooserCompletion(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime
  ) {
    let span = runtime.runtimeTraceRecorder.startSpan(
      name: "file_preview.choose_local_file.completion",
      category: .action,
      attributes: dispatchSpanAttributes(
        request: request,
        source: "file_preview_chooser",
        context: context
      )
    )
    _ = ActivityLaunchRecorder.record(
      result,
      request: request,
      context: context,
      store: runtime.activityEventStore,
      traceContext: span.context,
      runtimeTraceRecorder: runtime.runtimeTraceRecorder
    )
    span.finish(
      status: traceStatus(for: result),
      attributes: traceAttributes(for: result)
    )
  }

  @discardableResult
  static func dispatchWithTrace(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: CommandRoutingRuntime,
    source: String,
    confirmation: ActionDispatchConfirmation = .none,
    tracing: ActionDispatchTraceContext = ActionDispatchTraceContext()
  ) -> ActionDispatchResult {
    let span = tracing.runtimeTraceRecorder?.startSpan(
      name: "action.dispatch",
      category: .action,
      attributes: dispatchSpanAttributes(request: request, source: source, context: context)
    )
    let result = runtime.dispatcher.dispatch(request, context: context, confirmation: confirmation)
    let appendFailure = tracing.appendActivity(result, request, context, span?.context)
    if let appendFailure {
      span?.addEvent(
        name: "activity_event.append.failed",
        attributes: [
          "action.id": .string(request.id.rawValue),
          "diagnostic.code": .string("activity_event.append.failed"),
          "failure.message": .string(LaunchFailureDetail.format(appendFailure)),
        ]
      )
    }
    span?.finish(
      status: RuntimeLaunchBootstrap.traceStatus(for: result),
      attributes: traceAttributes(for: result)
    )

    return result
  }

  static func dispatchSpanAttributes(
    request: ActionRequest,
    source: String,
    context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "action.id": .string(request.id.rawValue),
      "action.source": .string(source),
    ]

    if let windowID = context.focusedWindowID {
      attributes["context.window_id"] = .string(windowID)
    }

    if let workspaceTabID = context.workspaceTab?.id {
      attributes["context.workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }

    if let paneID = context.commandDeliveryTargetPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(boundedContextPath(repoPath))
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private nonisolated static func contextAttributes(
    for context: ActionContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [:]

    if let windowID = context.focusedWindowID {
      attributes["context.window_id"] = .string(windowID)
    }

    if let workspaceTabID = context.workspaceTab?.id {
      attributes["context.workspace_tab_id"] = .string(workspaceTabID.rawValue)
    }

    if let paneID = context.commandDeliveryTargetPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(boundedContextPath(repoPath))
    }

    if let panelMode = context.activePanelMode {
      attributes["context.panel_mode"] = .string(panelMode.rawValue)
    }

    return attributes
  }

  private struct CommandPaletteTraceDependencies {
    let commandRoutingRuntime: CommandRoutingRuntime
    let activityEventStore: ActivityEventStore
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let postDispatchObserver: ActionPostDispatchObserver?
  }

  private nonisolated static func boundedContextPath(_ path: String) -> String {
    let value = path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL.path : path
    guard value.count > 160 else {
      return value
    }
    return "..." + value.suffix(157)
  }

  private static func shortcutLabelLookup(
    from map: EffectiveShortcutMap
  ) -> @Sendable (ActionRequest) -> String? {
    { request in
      ShortcutDisplayLabel.actionLabel(for: request, from: map) { $0.normalized }
    }
  }

  private nonisolated static func runOnMainActor(
    _ operation: @escaping @MainActor @Sendable () -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(operation)
    } else {
      Task { @MainActor in
        operation()
      }
    }
  }

  private static func traceStatus(for result: ActionDispatchResult) -> RuntimeTraceStatus {
    switch result {
    case .succeeded:
      return .succeeded
    case .failed, .unavailable, .requiresConfirmation:
      return .failed
    }
  }

  private static func traceAttributes(for result: ActionDispatchResult) -> [String:
    RuntimeTraceAttributeValue]
  {
    switch result {
    case .succeeded:
      return ["action.result": .string("succeeded")]
    case .failed(let failure):
      return [
        "action.result": .string("failed"),
        "diagnostic.code": .string(failure.diagnostic.diagnosticCode),
      ]
    case .unavailable(let unavailable):
      return [
        "action.result": .string("unavailable"),
        "diagnostic.code": .string(unavailable.diagnosticCode),
      ]
    case .requiresConfirmation:
      return [
        "action.result": .string("requires_confirmation"),
        "diagnostic.code": .string("requires_confirmation"),
      ]
    }
  }
}

@MainActor
private final class CommandUsageScoreCache: @unchecked Sendable {
  private let loadScores: @Sendable () throws -> [ActionID: Int]
  private let recordUse: @Sendable (ActionID) throws -> Void
  private var isLoading = false
  private var hasLoaded = false
  private var scoreGeneration = 0
  private var pendingLoadTask: Task<Void, Never>?
  private var pendingWriteTasks: [UUID: Task<Void, Never>] = [:]
  var onScoresChanged: (@MainActor () -> Void)?
  private(set) var scores: [ActionID: Int] = [:]

  init(
    loadScores: @escaping @Sendable () throws -> [ActionID: Int],
    recordUse: @escaping @Sendable (ActionID) throws -> Void
  ) {
    self.loadScores = loadScores
    self.recordUse = recordUse
  }

  func warmIfNeeded() {
    guard !isLoading && !hasLoaded else {
      return
    }

    isLoading = true
    let loadGeneration = scoreGeneration
    let loadScores = loadScores
    pendingLoadTask = Task.detached(priority: .utility) {
      let loadedScores = (try? loadScores()) ?? [:]
      await MainActor.run {
        self.isLoading = false
        guard self.scoreGeneration == loadGeneration else {
          return
        }
        self.scores = loadedScores
        self.hasLoaded = true
        self.onScoresChanged?()
      }
    }
  }

  func waitForPendingLoad() async {
    await pendingLoadTask?.value
  }

  func record(_ actionID: ActionID) {
    scoreGeneration += 1
    scores[actionID, default: 0] += 1
    hasLoaded = true
    onScoresChanged?()
    let recordUse = recordUse
    let taskID = UUID()
    let task = Task(priority: .utility) { @MainActor [weak self] in
      await Task.detached(priority: .utility) {
        try? recordUse(actionID)
      }.value
      self?.pendingWriteTasks.removeValue(forKey: taskID)
    }
    pendingWriteTasks[taskID] = task
  }

  func waitForPendingWrites() async {
    while !pendingWriteTasks.isEmpty {
      let tasks = Array(pendingWriteTasks.values)
      for task in tasks {
        await task.value
      }
    }
  }
}

@MainActor
private final class CommandPaletteControllerBox {
  weak var controller: CommandPaletteController?
}

private enum TmuxSelectionCommandResolution {
  case noOp
  case command([String])
  case failed(TmuxTerminalContextDiagnosticCode)
}

private final class TmuxNavigationCommandResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedValue: TmuxCommandResult?

  var value: TmuxCommandResult? {
    lock.lock()
    defer { lock.unlock() }
    return storedValue
  }

  func set(_ value: TmuxCommandResult) {
    lock.lock()
    storedValue = value
    lock.unlock()
  }
}

private final class TmuxNavigationRefreshResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var storedValue: TmuxTerminalContextProviderSnapshot?

  var value: TmuxTerminalContextProviderSnapshot? {
    lock.lock()
    defer { lock.unlock() }
    return storedValue
  }

  func set(_ value: TmuxTerminalContextProviderSnapshot) {
    lock.lock()
    storedValue = value
    lock.unlock()
  }
}

extension TmuxTerminalContextProviderSnapshot {
  fileprivate var soleActiveWindowPaneID: String? {
    let activePaneIDs = activeWindowPanes.filter(\.isActive).map(\.id).filter { !$0.isEmpty }
    return activePaneIDs.count == 1 ? activePaneIDs[0] : nil
  }

  fileprivate var navigationEffectiveActivePaneID: String? {
    if clientIdentity == nil, let soleActiveWindowPaneID {
      return soleActiveWindowPaneID
    }
    guard let activePaneID, !activePaneID.isEmpty else {
      return nil
    }
    return activePaneID
  }

  fileprivate var isNavigationWindowZoomed: Bool {
    activeWindowPanes.contains { $0.isZoomed }
  }

  fileprivate func normalizedNavigationProvider() -> TmuxTerminalContextProviderSnapshot {
    guard clientIdentity == nil, let soleActiveWindowPaneID, activePaneID != soleActiveWindowPaneID
    else {
      return self
    }
    var provider = self
    provider.activePaneID = soleActiveWindowPaneID
    return provider
  }

  fileprivate func hasPaneAdjacent(
    to paneID: String,
    direction: ToolPaneNavigationDirection
  ) -> Bool {
    adjacentPaneID(to: paneID, direction: direction) != nil
  }

  fileprivate func adjacentPaneID(
    to paneID: String,
    direction: ToolPaneNavigationDirection
  ) -> String? {
    guard let source = activeWindowPanes.first(where: { $0.id == paneID }) else {
      return nil
    }
    return
      activeWindowPanes
      .filter { $0.id != paneID && source.isAdjacent(to: $0, direction: direction) }
      .sorted {
        source.adjacencySortKey(for: $0, direction: direction)
          < source.adjacencySortKey(for: $1, direction: direction)
      }
      .first?.id
  }

  fileprivate func edgePaneID(for edge: ToolPaneNavigationDirection) -> String? {
    guard !activeWindowPanes.isEmpty else {
      return nil
    }
    let candidates: [TmuxActiveWindowPaneSnapshot]
    switch edge {
    case .left:
      guard let edgeCoordinate = activeWindowPanes.map(\.left).min() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.left == edgeCoordinate }
    case .right:
      guard let edgeCoordinate = activeWindowPanes.map(\.right).max() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.right == edgeCoordinate }
    case .up:
      guard let edgeCoordinate = activeWindowPanes.map(\.top).min() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.top == edgeCoordinate }
    case .down:
      guard let edgeCoordinate = activeWindowPanes.map(\.bottom).max() else {
        return nil
      }
      candidates = activeWindowPanes.filter { $0.bottom == edgeCoordinate }
    }
    return candidates.count == 1 ? candidates[0].id : nil
  }
}

extension TmuxActiveWindowPaneSnapshot {
  fileprivate var right: Int {
    left + width
  }

  fileprivate var bottom: Int {
    top + height
  }

  fileprivate func isAdjacent(
    to candidate: TmuxActiveWindowPaneSnapshot,
    direction: ToolPaneNavigationDirection
  ) -> Bool {
    switch direction {
    case .left:
      candidate.right <= left && verticalRangeOverlaps(candidate)
    case .right:
      candidate.left >= right && verticalRangeOverlaps(candidate)
    case .up:
      candidate.bottom <= top && horizontalRangeOverlaps(candidate)
    case .down:
      candidate.top >= bottom && horizontalRangeOverlaps(candidate)
    }
  }

  private func verticalRangeOverlaps(_ candidate: TmuxActiveWindowPaneSnapshot) -> Bool {
    top < candidate.bottom && candidate.top < bottom
  }

  private func horizontalRangeOverlaps(_ candidate: TmuxActiveWindowPaneSnapshot) -> Bool {
    left < candidate.right && candidate.left < right
  }

  fileprivate func adjacencySortKey(
    for candidate: TmuxActiveWindowPaneSnapshot,
    direction: ToolPaneNavigationDirection
  ) -> TmuxPaneAdjacencySortKey {
    let distance: Int
    let overlap: Int
    switch direction {
    case .left:
      distance = left - candidate.right
      overlap = min(bottom, candidate.bottom) - max(top, candidate.top)
    case .right:
      distance = candidate.left - right
      overlap = min(bottom, candidate.bottom) - max(top, candidate.top)
    case .up:
      distance = top - candidate.bottom
      overlap = min(right, candidate.right) - max(left, candidate.left)
    case .down:
      distance = candidate.top - bottom
      overlap = min(right, candidate.right) - max(left, candidate.left)
    }
    return TmuxPaneAdjacencySortKey(distance: distance, overlap: -overlap, id: candidate.id)
  }
}

private struct TmuxPaneAdjacencySortKey: Comparable {
  let distance: Int
  let overlap: Int
  let id: String

  static func < (lhs: TmuxPaneAdjacencySortKey, rhs: TmuxPaneAdjacencySortKey) -> Bool {
    if lhs.distance != rhs.distance {
      return lhs.distance < rhs.distance
    }
    if lhs.overlap != rhs.overlap {
      return lhs.overlap < rhs.overlap
    }
    return lhs.id < rhs.id
  }
}

extension NvimRPCNavigationKind {
  fileprivate var requiredCapability: NvimTerminalContextCapability {
    switch self {
    case .tryMove:
      .tryMove
    case .focusEdge:
      .focusEdge
    }
  }
}

extension ActionDispatchResult {
  fileprivate var filePreviewActionResult: FilePreviewActionResult {
    switch self {
    case .succeeded:
      return .succeeded
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    case .requiresConfirmation:
      return .failed(
        ActionDispatchFailure(
          message: "File preview action unexpectedly required confirmation.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "file_tree.open_preview",
            domain: .fileTree,
            severity: .error,
            recovery: .needsUserAction,
            message: "File preview action unexpectedly required confirmation.",
            diagnosticCode: "file_tree_preview_confirmation_unsupported"
          )
        ))
    }
  }
}

private func fileTreeActionTarget(from request: ActionRequest) -> FileTreeActionTarget {
  FileTreeActionTarget(
    actionID: request.id,
    path: fileTreeActionStringPayload("path", in: request.payload),
    rootPath: fileTreeActionStringPayload("root_path", in: request.payload)
  )
}

func makeFileTreePanelPresentation(
  treeState: FileTreePanelState,
  searchSnapshot: FileTreePanelSearchSnapshot?,
  searchWorkIdentities: Set<FileSearchPresentationWorkIdentity>
) -> FileTreePanelPresentation {
  let rootContext = treeState.rootContext
  let compatibleSearchSnapshot: FileTreePanelSearchSnapshot? = searchSnapshot.flatMap { snapshot in
    guard let rootContext, snapshot.rootPath == rootContext.rootPath else {
      return nil
    }
    guard snapshot.identity.workspaceID == rootContext.workspaceID,
      snapshot.identity.workspaceTabID == rootContext.workspaceTabID,
      snapshot.identity.sourcePaneContentID == rootContext.sourcePaneContentID,
      snapshot.identity.rootGeneration == rootContext.contextGeneration
    else {
      return nil
    }
    return snapshot
  }
  let treeIsRefreshing =
    !treeState.refreshIdentities.isEmpty
    || {
      if case .loading = treeState.directoryState {
        return true
      }
      return false
    }()

  return FileTreePanelPresentation(
    state: treeState,
    searchSnapshot: compatibleSearchSnapshot,
    isRefreshing: treeIsRefreshing
      || rootContext.map { context in
        searchWorkIdentities.contains { $0.matches(context) }
      } == true,
    compactFailure: fileTreePanelCompactFailure(
      treeState: treeState,
      searchSnapshot: compatibleSearchSnapshot
    )
  )
}

private func fileTreePanelCompactFailure(
  treeState: FileTreePanelState,
  searchSnapshot: FileTreePanelSearchSnapshot?
) -> FileTreePanelCompactFailure? {
  let hasRetainedTreeContent: Bool = {
    if case .loaded = treeState.directoryState {
      return true
    }
    return false
  }()
  let treeFailed = hasRetainedTreeContent && !treeState.refreshFailures.isEmpty
  let searchFailed: Bool = {
    guard let searchSnapshot, searchSnapshot.hasAcceptedQueryPresentation else {
      return false
    }
    if case .failed = searchSnapshot.status {
      return true
    }
    if searchSnapshot.status == .unavailable(.storageUnavailable) {
      return true
    }
    return false
  }()
  guard treeFailed || searchFailed else {
    return nil
  }

  let detail: String
  switch (treeFailed, searchFailed) {
  case (true, true):
    detail = "Some folders and search results could not be refreshed."
  case (true, false):
    detail = "Some folders could not be refreshed."
  case (false, true):
    detail = "Search results could not be refreshed."
  case (false, false):
    return nil
  }
  return FileTreePanelCompactFailure(title: "Files refresh failed", detail: detail)
}

private func fileTreeActionStringPayload(
  _ key: String,
  in payload: [String: ActionPayload]
) -> String? {
  guard case .string(let value) = payload[key] else {
    return nil
  }
  return value
}

private struct TmuxRuntimeServerSelector {
  let argv: [String]

  init?(provider: TmuxTerminalContextProviderSnapshot) {
    if let socketPath = provider.socketPath, !socketPath.isEmpty {
      argv = ["-S", socketPath]
      return
    }
    if let socketName = provider.socketName, !socketName.isEmpty {
      argv = ["-L", socketName]
      return
    }
    return nil
  }
}

@MainActor
private final class IbudoRuntimeBox: @unchecked Sendable {
  weak var runtime: IbudoRuntime?
}

@MainActor
private final class SessionPersistenceCoordinatorBox: @unchecked Sendable {
  weak var coordinator: SessionPersistenceCoordinator?
}
