import AppKit
import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(WorkspaceLifecycle) @_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI

typealias ActionPostDispatchObserver = @MainActor (ActionRequest, ActionDispatchResult) -> Void
typealias WorkspaceTabStoreMutationObserver =
  @MainActor (WorkspaceTabStoreMutationNotification) -> Void
typealias LocalFilePreviewChooser = @MainActor (URL?) -> LocalFilePreviewChooserResult
typealias LocalControlEndpointFactory =
  @MainActor (
    LocalControlRuntimeIdentity, WorkspaceStore, CommandRoutingRuntime, RuntimeTraceRecorder,
    ActionPostDispatchObserver?, @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    LocalControlNvimProviderLifecycle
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

  init(
    workspaceTabAction: ActionRequest,
    result: ActionDispatchResult,
    persistsSession: Bool = true
  ) {
    self.workspaceTabAction = workspaceTabAction
    self.result = result
    self.persistsSession = persistsSession
  }
}

@MainActor
private final class LocalControlEndpointEnvironmentReference {
  var endpoint: LocalControlEndpointLifecycle?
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
  let snippetStore: SnippetStore
  let actionDispatcher: ActionDispatcher
  let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  let localControlEndpoint: LocalControlEndpointLifecycle?
  let commandUsageStore: CommandUsageStore
  let commandPaletteController: CommandPaletteController
  let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  let postDispatchObserver: ActionPostDispatchObserver?
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  private var terminalContextProviderStore: TerminalContextProviderStore
  private(set) var snippets: [Snippet]
  private(set) var snippetsLoadState: SnippetsPanelLoadState
  private var workspaceDeletionConfirmedPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] =
      [:]
  private var workspaceDeletionPendingPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] =
      [:]

  init(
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
    snippetStore: SnippetStore,
    snippets: [Snippet],
    snippetsLoadState: SnippetsPanelLoadState,
    actionDispatcher: ActionDispatcher,
    localControlRuntimeIdentity: LocalControlRuntimeIdentity,
    localControlEndpoint: LocalControlEndpointLifecycle?,
    commandUsageStore: CommandUsageStore,
    commandPaletteController: CommandPaletteController,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?,
    postDispatchObserver: ActionPostDispatchObserver?,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?,
    terminalContextProviderStore: TerminalContextProviderStore = TerminalContextProviderStore()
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
    self.snippetStore = snippetStore
    self.snippets = snippets
    self.snippetsLoadState = snippetsLoadState
    self.actionDispatcher = actionDispatcher
    self.localControlRuntimeIdentity = localControlRuntimeIdentity
    self.localControlEndpoint = localControlEndpoint
    self.commandUsageStore = commandUsageStore
    self.commandPaletteController = commandPaletteController
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.postDispatchObserver = postDispatchObserver
    self.workspaceTabMutationObserver = workspaceTabMutationObserver
    self.workspaceProjectionInvalidationObserver = workspaceProjectionInvalidationObserver
    self.terminalContextProviderStore = terminalContextProviderStore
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
  }

  func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    workspaceRuntimeAccess.selectedBonsplitSurface()
  }

  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let context = workspaceRuntimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
    recordTerminalContextTrace(in: context)
    return context
  }

  func terminalContextProviderSnapshot() -> TerminalContextProviderStoreSnapshot {
    terminalContextProviderStore.snapshot()
  }

  func recordNvimTerminalContextProvider(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) {
    terminalContextProviderStore.recordNvimProvider(provider, for: paneID)
    terminalContextProviderDidMutate()
  }

  func recordNvimRegistration(
    _ provider: NvimTerminalContextProviderSnapshot,
    for paneID: PaneContentID
  ) -> Bool {
    let generation = terminalContextProviderStore.generation
    terminalContextProviderStore.recordNvimRegistration(provider, for: paneID)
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
    terminalContextProviderStore.recordNvimUpdate(provider, for: paneID)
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
    if didMutate {
      terminalContextProviderDidMutate(recordingLocalControlMutation: false)
    }
    return didMutate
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

  func removeTerminalContextProviders(for paneID: PaneContentID) {
    terminalContextProviderStore.removeRecordedProviders(for: paneID)
    terminalContextProviderDidMutate()
  }

  func applicationWillTerminate() {
    localControlEndpoint?.stop()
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

  private func refreshActionContextProjection(refreshingCommandPaletteContext: Bool = false) {
    workspaceProjectionInvalidationObserver?()
    if refreshingCommandPaletteContext {
      RuntimeLaunchBootstrap.refreshCommandPaletteResultsIfOpen(
        controller: commandPaletteController
      ) { focusedWindowID in
        currentActionContext(focusedWindowID: focusedWindowID)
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
      context.focusedPane?.resolvedTerminalContext,
      context.lastTerminalLikePane?.resolvedTerminalContext,
    ].compactMap({ $0 }) where recordedPaneIDs.insert(resolvedContext.paneContentID).inserted {
      recorder.record(resolvedContext)
    }
  }

  func reconcileFilePreviewRuntimes() async {
    await filePreviewRuntimeStore.reconcile(
      workspaces: workspaceStore.workspaces.map {
        FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
      }
    )
  }

  func scheduleFilePreviewRuntimeReconcile() {
    Task { @MainActor in
      await reconcileFilePreviewRuntimes()
    }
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

  func refreshSnippets() {
    do {
      snippets = try snippetStore.listSnippets()
      snippetsLoadState = .idle
    } catch {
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
  }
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
    openSnippetEditor: @escaping @MainActor @Sendable (Snippet) -> Void = { _ in },
    openSnippetCreateEditor: @escaping @MainActor @Sendable () -> Void = {},
    openSSHPicker: @escaping @MainActor @Sendable () -> Void = {},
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
    nvimRPCClient: any NvimRPCClient = NvimUnixRPCClient(),
    localControlEndpointFactory: @escaping LocalControlEndpointFactory =
      defaultLocalControlEndpointFactory
  ) throws -> IbudoRuntime {
    let runtimeTraceRecorder = runtimeTraceRecorder ?? defaultRuntimeTraceRecorder()
    let runtimeSpan = runtimeTraceRecorder.startSpan(name: "startup.runtime", category: .startup)

    do {
      let usageStore = CommandUsageStore(database: database)
      let snippetStore = SnippetStore(database: database)
      let initialSnippetState = loadSnippets(from: snippetStore)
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
          copyToPasteboard: copyToPasteboard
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
      let localControlRuntimeIdentity = LocalControlRuntimeIdentity()
      let localControlEndpointEnvironmentReference = LocalControlEndpointEnvironmentReference()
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
      let filePreviewRuntimeStore = FilePreviewRuntimeStore(
        service: LocalFilePreviewService(),
        traceRecorder: runtimeTraceRecorder,
        contextUpdateHandler: { update in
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
                terminalRuntimeRegistry.focus(paneContent.id)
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
                terminalRuntimeRegistry.focus(paneContentID)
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
        copyToPasteboard: { value in
          copyToPasteboard(value)
          return true
        }
      )
      let filePreviewActions = FilePreviewActionHandlers(
        openChooser: {
          guard let runtime = runtimeBox.runtime else {
            return .unavailable(
              ActionUnavailable(
                reason: "File preview runtime is not available.",
                diagnosticCode: "missing_file_preview_runtime"
              ))
          }
          let context = runtime.currentActionContext()
          let initialDirectory =
            context.lastTerminalLikePane?.localCWD.map {
              URL(fileURLWithPath: $0, isDirectory: true)
            } ?? URL(fileURLWithPath: defaultTerminalCWD, isDirectory: true)
          switch localFilePreviewChooser(initialDirectory) {
          case .cancelled:
            return .succeeded
          case .selected(let location):
            let request = ActionRequest(
              id: "file_preview.open",
              payload: ["path": .string(location.path)]
            )
            let result = runtime.actionDispatcher.dispatch(request, context: context)
            runtime.postDispatchObserver?(request, result)
            return filePreviewActionResult(from: result)
          case .unavailable(let unavailable):
            return .unavailable(unavailable)
          case .failed(let failure):
            return .failed(failure)
          }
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
          let context = FilePreviewPaneContext(location: location)
          let result: WorkspaceTabLocalFilePreviewCreateResult
          if let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: targetTabID) {
            if let existing = store.tabs.first(where: { $0.id == targetTabID })?.paneContents.first(
              where: {
                $0.kind == .filePreview
                  && $0.filePreviewContext?.location.matchesSameLocalFile(location) == true
              })
            {
              switch surface.performFocus(paneContentID: existing.id) {
              case .succeeded:
                result = .focusedExisting(existing.id)
              case .unavailable(let reason), .rejected(let reason):
                result = .layoutRejected(reason)
              }
            } else if let paneContent = store.reserveLocalFilePreviewPaneContent(
              context: context,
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
            result = store.createOrFocusLocalFilePreviewPane(context: context, in: targetTabID)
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
          onTabClosed: { _ in
            runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
          }
        ),
        paneActions: .storeBacked(
          storeProvider: { resolvedWorkspaceStore().selectedTabStore },
          storeProviderForContext: workspaceTabStoreForContext,
          terminalRuntimeRegistry: terminalRuntimeRegistry,
          runtimeTraceRecorder: runtimeTraceRecorder,
          activityEventStore: activityEventStore,
          lastPaneExitPolicy: configuration?.config.terminal.whenLastPaneExits ?? .default,
          onTabClosed: { _ in
            runtimeBox.runtime?.scheduleFilePreviewRuntimeReconcile()
          },
          surfaceForTab: bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
        ),
        terminalConfigActions: terminalConfigActions,
        sshActions: sshActions,
        filePreviewActions: filePreviewActions,
        nvimActions: nvimActions,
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
      let workspaceRuntimeAccess = WorkspaceRuntimeAccess(
        workspaceStore: activeWorkspaceStore,
        bonsplitSurfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        terminalContextProviders: {
          runtimeBox.runtime?.terminalContextProviderSnapshot()
            ?? TerminalContextProviderStore().snapshot()
        }
      )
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
          recordLocalControlContextMutationIfNeeded(
            request: request,
            result: result,
            registry: registry,
            isDurableSessionAction: initializedSessionPersistenceCoordinator
              .isDurableSessionAction,
            identity: localControlRuntimeIdentity,
            workspaceStore: activeWorkspaceStore
          )
        }
      )
      let effectiveWorkspaceTabMutationObserver = composeWorkspaceTabStoreMutationObservers(
        workspaceTabMutationObserver,
        { notification in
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
        workspaceTabMutationObserver: effectiveWorkspaceTabMutationObserver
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
        factory: localControlEndpointFactory
      )
      localControlEndpointEnvironmentReference.endpoint = localControlEndpoint
      terminalRuntimeBootstrap.prepareExistingTerminals(
        in: workspaceTabStore, launchMode: workspaceLaunchState.initialTerminalLaunchMode)
      Task { @MainActor in
        await filePreviewRuntimeStore.reconcile(
          workspaces: activeWorkspaceStore.workspaces.map {
            FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
          }
        )
      }
      if workspaceLaunchState.initialTerminalLaunchMode == .deferRestoredSession,
        let restoredWorkspaces = restorePlan.flatMap(restoredWorkspaceRecords(from:))
      {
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
      let controller = commandPaletteController(
        registry: registry,
        controllerBox: controllerBox,
        snippetsProvider: { runtimeBox.runtime?.snippets ?? initialSnippetState.snippets },
        usageScoreCache: usageScoreCache,
        recorder: recorder,
        restoreFocus: terminalRuntimeRegistry.restoreCommandPaletteFocus,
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
        snippetStore: snippetStore,
        snippets: initialSnippetState.snippets,
        snippetsLoadState: initialSnippetState.loadState,
        actionDispatcher: actionDispatcher,
        localControlRuntimeIdentity: localControlRuntimeIdentity,
        localControlEndpoint: localControlEndpoint,
        commandUsageStore: usageStore,
        commandPaletteController: controller,
        sessionPersistenceCoordinator: initializedSessionPersistenceCoordinator,
        postDispatchObserver: effectivePostDispatchObserver,
        workspaceTabMutationObserver: effectiveWorkspaceTabMutationObserver,
        workspaceProjectionInvalidationObserver: workspaceProjectionInvalidationObserver,
        terminalContextProviderStore: TerminalContextProviderStore()
      )
      runtimeBox.runtime = runtime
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
        nvimLifecycle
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

  private struct NvimOpenFileTarget {
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let paneID: PaneContentID
    let provider: NvimTerminalContextProviderSnapshot
  }

  private struct NvimTraceTarget {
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
  }

  private enum NvimOpenFileTargetResolution {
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

  private static func nvimOpenFileTarget(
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
    if context.focusedPane?.id == paneID {
      return context.focusedPane?.kind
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
    if let focusedPane = context.focusedPane, focusedPane.kind.isTerminalLike {
      return focusedPane.id
    }
    return context.lastTerminalLikePane?.id
  }

  private static func nvimTraceTarget(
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

  private static func nvimResolvedInstanceID(
    for paneID: PaneContentID,
    context: ActionContextSnapshot
  ) -> String? {
    if context.focusedPane?.id == paneID {
      return context.focusedPane?.resolvedTerminalContext?.nvim.instanceID
    }
    if context.lastTerminalLikePane?.id == paneID {
      return context.lastTerminalLikePane?.resolvedTerminalContext?.nvim.instanceID
    }
    return nil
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

  private static func defaultLocalControlEndpointFactory(
    identity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    commandRoutingRuntime: CommandRoutingRuntime,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    postDispatchObserver: ActionPostDispatchObserver?,
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot,
    nvimLifecycle: LocalControlNvimProviderLifecycle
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

  private static func loadSnippets(
    from store: SnippetStore
  ) -> (snippets: [Snippet], loadState: SnippetsPanelLoadState) {
    do {
      return (try store.listSnippets(), .idle)
    } catch {
      return ([], .failed("Could not load snippets."))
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
    copyToPasteboard: @escaping @Sendable (String) -> Void
  ) -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { context in
        let span = runtimeTraceRecorder.startSpan(
          name: "palette.open",
          category: .action,
          attributes: contextAttributes(for: context)
        )
        runOnMainActor { controllerBox.controller?.open(context: context) }
        span.finish(status: .succeeded)
        return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { context in
        let text = ShellActionContextFormatter.format(context)
        runOnMainActor { copyToPasteboard(text) }
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      }
    )
  }

  private static func commandPaletteController(
    registry: ActionRegistry,
    controllerBox: CommandPaletteControllerBox,
    snippetsProvider: @escaping @MainActor () -> [Snippet],
    usageScoreCache: CommandUsageScoreCache,
    recorder: AppLifecycleRecording,
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void,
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
          activeContexts: ActionContextDeriver.activeContexts(for: capturedContext),
          paletteOpen: controllerBox.controller?.isOpen == true
        )
        usageScoreCache.warmIfNeeded()
        let scores = usageScoreCache.scores
        let rows =
          source.rows(context: context)
          + SnippetRootSearchSource(snippets: snippetsProvider()).rows(context: context)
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
      confirmAction: { prompt, _, _ in
        confirmAction(prompt)
      },
      restoreFocus: restoreFocus,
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

    if let paneID = context.focusedPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(repoPath)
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

    if let paneID = context.focusedPane?.id {
      attributes["context.pane_id"] = .string(paneID.rawValue)
    }

    if let repoPath = context.repo?.root {
      attributes["context.repo_path"] = .string(repoPath)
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

extension TerminalRuntimeRegistry {
  fileprivate func restoreCommandPaletteFocus(_ context: ActionContextSnapshot) {
    guard
      let focusedPane = context.focusedPane,
      focusedPane.kind.isTerminalLike
    else {
      return
    }

    focus(focusedPane.id)
  }
}

@MainActor
private final class CommandUsageScoreCache: @unchecked Sendable {
  private let loadScores: @Sendable () throws -> [ActionID: Int]
  private let recordUse: @Sendable (ActionID) throws -> Void
  private var isLoading = false
  private var hasLoaded = false
  private var scoreGeneration = 0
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
    Task.detached(priority: .utility) {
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

  func record(_ actionID: ActionID) {
    scoreGeneration += 1
    scores[actionID, default: 0] += 1
    hasLoaded = true
    onScoresChanged?()
    let recordUse = recordUse
    Task.detached(priority: .utility) {
      try? recordUse(actionID)
    }
  }
}

@MainActor
private final class CommandPaletteControllerBox {
  weak var controller: CommandPaletteController?
}

@MainActor
private final class IbudoRuntimeBox: @unchecked Sendable {
  weak var runtime: IbudoRuntime?
}

@MainActor
private final class SessionPersistenceCoordinatorBox: @unchecked Sendable {
  weak var coordinator: SessionPersistenceCoordinator?
}
