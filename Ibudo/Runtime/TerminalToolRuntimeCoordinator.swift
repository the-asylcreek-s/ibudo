import Bonsplit
import Dispatch
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
final class TerminalToolRuntimeCoordinator {
  let workspacePaneRuntimeCoordinator: WorkspacePaneRuntimeCoordinator
  let gitRuntimeCoordinator: GitRuntimeCoordinator
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let localPortDiscoveryStore: LocalPortDiscoveryStore
  let commandPaletteController: CommandPaletteController
  let nvimRPCClient: any NvimRPCClient
  let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  let workspaceStore: WorkspaceStore
  let terminalContextProviders: TerminalContextProviderState
  let pendingTmuxWork: TmuxPendingWorkState
  let tmuxContextProvider: TmuxContextProvider
  let terminalMetadataCoordinator: TerminalMetadataCoordinator
  lazy var tmuxEventForwarder = makeTmuxEventForwarder()
  let tmuxNow: @MainActor @Sendable () -> Date
  let tmuxProviderRefreshWait: @Sendable (DispatchSemaphore, TimeInterval) -> Bool
  private let focusPane:
    @MainActor (
      PaneContentID,
      WorkspaceTabID?,
      ActionContextSnapshot,
      FocusTransitionReason
    ) -> ActionDispatchResult
  private let scheduleFileTreeReconcile: @MainActor () -> Void
  private let scheduleGitFocusedRepoReconcile: @MainActor () -> Void
  private let refreshActionContext: @MainActor (Bool) -> Void
  private let performObservedDispatch:
    @MainActor (
      ActionRequest,
      ActionContextSnapshot
    ) -> ActionDispatchResult

  static let tmuxPaletteDispatchActionIDs: Set<ActionID> = [
    "tool.tmux.select_session",
    "tool.tmux.select_window",
    "tool.tmux.select_pane",
  ]

  init(
    workspacePaneRuntimeCoordinator: WorkspacePaneRuntimeCoordinator,
    gitRuntimeCoordinator: GitRuntimeCoordinator,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    localPortDiscoveryStore: LocalPortDiscoveryStore,
    commandPaletteController: CommandPaletteController,
    nvimRPCClient: any NvimRPCClient,
    localControlRuntimeIdentity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    terminalContextProviderStore: TerminalContextProviderStore,
    tmuxIdentityRegistry: TmuxIdentityRegistry,
    tmuxContextProvider: TmuxContextProvider,
    terminalMetadataCoordinator: TerminalMetadataCoordinator,
    tmuxNow: @escaping @MainActor @Sendable () -> Date,
    tmuxProviderRefreshWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool,
    focusPane:
      @escaping @MainActor (
        PaneContentID,
        WorkspaceTabID?,
        ActionContextSnapshot,
        FocusTransitionReason
      ) -> ActionDispatchResult,
    scheduleFileTreeReconcile: @escaping @MainActor () -> Void,
    scheduleGitFocusedRepoReconcile: @escaping @MainActor () -> Void,
    refreshActionContext: @escaping @MainActor (Bool) -> Void,
    dispatchObservedAction:
      @escaping @MainActor (
        ActionRequest,
        ActionContextSnapshot
      ) -> ActionDispatchResult
  ) {
    self.workspacePaneRuntimeCoordinator = workspacePaneRuntimeCoordinator
    self.gitRuntimeCoordinator = gitRuntimeCoordinator
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.localPortDiscoveryStore = localPortDiscoveryStore
    self.commandPaletteController = commandPaletteController
    self.nvimRPCClient = nvimRPCClient
    self.localControlRuntimeIdentity = localControlRuntimeIdentity
    self.workspaceStore = workspaceStore
    self.terminalContextProviders = TerminalContextProviderState(
      store: terminalContextProviderStore,
      tmuxIdentityRegistry: tmuxIdentityRegistry
    )
    self.pendingTmuxWork = TmuxPendingWorkState()
    self.tmuxContextProvider = tmuxContextProvider
    self.terminalMetadataCoordinator = terminalMetadataCoordinator
    self.tmuxNow = tmuxNow
    self.tmuxProviderRefreshWait = tmuxProviderRefreshWait
    self.focusPane = focusPane
    self.scheduleFileTreeReconcile = scheduleFileTreeReconcile
    self.scheduleGitFocusedRepoReconcile = scheduleGitFocusedRepoReconcile
    self.refreshActionContext = refreshActionContext
    self.performObservedDispatch = dispatchObservedAction
  }

  func paneOwner(for paneID: PaneContentID) -> WorkspaceRuntimeOwner? {
    workspacePaneRuntimeCoordinator.paneOwner(for: paneID)
  }

  func tabStore(containing tabID: WorkspaceTabID) -> WorkspaceTabStore? {
    workspacePaneRuntimeCoordinator.tabStore(containing: tabID)
  }

  var selectedWorkspaceTabStore: WorkspaceTabStore {
    workspacePaneRuntimeCoordinator.selectedWorkspaceTabStore
  }

  func focusPaneKeyboardOwner(
    _ paneID: PaneContentID,
    tabID: WorkspaceTabID?,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> ActionDispatchResult {
    focusPane(paneID, tabID, context, reason)
  }

  func scheduleFileTreeRuntimeReconcile() {
    scheduleFileTreeReconcile()
  }

  func scheduleGitFocusedRepoRuntimeReconcile() {
    scheduleGitFocusedRepoReconcile()
  }

  func refreshActionContextProjection(refreshingCommandPaletteContext: Bool) {
    refreshActionContext(refreshingCommandPaletteContext)
  }

  func dispatchObservedAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    performObservedDispatch(request, context)
  }
}
