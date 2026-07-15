import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
final class WorkspacePaneRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let workspaceRuntimeAccess: WorkspaceRuntimeAccess
  private let terminalRuntimeRegistry: TerminalRuntimeRegistry
  private let terminalRuntimeBootstrap: TerminalRuntimeBootstrap
  private let terminalExitRouter: TerminalExitRouter
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let paneKeyboardFocusState: PaneKeyboardFocusState
  private let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  private var workspaceDeletionConfirmedPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] = [:]
  private var workspaceDeletionPendingPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] = [:]

  init(
    workspaceStore: WorkspaceStore,
    workspaceRuntimeAccess: WorkspaceRuntimeAccess,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap,
    terminalExitRouter: TerminalExitRouter,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    paneKeyboardFocusState: PaneKeyboardFocusState,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  ) {
    self.workspaceStore = workspaceStore
    self.workspaceRuntimeAccess = workspaceRuntimeAccess
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.terminalExitRouter = terminalExitRouter
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.paneKeyboardFocusState = paneKeyboardFocusState
    self.workspaceProjectionInvalidationObserver = workspaceProjectionInvalidationObserver
  }

  var selectedWorkspaceTabStore: WorkspaceTabStore {
    workspaceRuntimeAccess.selectedTabStore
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

  func clearPaneKeyboardOwner() {
    paneKeyboardFocusState.clear()
  }

  func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    workspaceRuntimeAccess.selectedBonsplitSurface()
  }

  func selectedActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    workspaceRuntimeAccess.selectedActionContext(focusedWindowID: focusedWindowID)
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String?
  ) -> ActionContextSnapshot? {
    workspaceRuntimeAccess.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
  }

  func createWorkspace(
    name: String?,
    didActivateSelectedWorkspace: @MainActor () -> Void
  ) -> WorkspaceStoreCreateResult {
    let result = workspaceStore.createWorkspace(name: name)
    activateSelectedWorkspace()
    didActivateSelectedWorkspace()
    return result
  }

  func selectWorkspace(
    _ id: WorkspaceID,
    didActivateSelectedWorkspace: @MainActor () -> Void
  ) -> WorkspaceStoreSelectResult {
    let result = workspaceStore.selectWorkspace(id)
    if case .selected = result {
      activateSelectedWorkspace()
      didActivateSelectedWorkspace()
    }
    return result
  }

  func renameWorkspace(_ id: WorkspaceID, name: String) -> WorkspaceStoreRenameResult {
    let result = workspaceStore.renameWorkspace(id, name: name)
    if case .renamed = result {
      workspaceProjectionInvalidationObserver?()
    }
    return result
  }

  func deleteWorkspace(
    _ id: WorkspaceID,
    confirmation: ActionDispatchConfirmation,
    removeTerminalContextProviders: @MainActor (PaneContentID) -> Void,
    didActivateSelectedWorkspace: @MainActor () -> Void,
    didDeleteWorkspace: @MainActor () -> Void
  ) -> WorkspaceDeletionRuntimeResult {
    switch workspaceStore.deletionPlan(for: id) {
    case .protectedDefault(let workspaceID):
      clearDeletionPrompts(for: workspaceID)
      return .protectedDefault(workspaceID)
    case .notFound(let workspaceID):
      clearDeletionPrompts(for: workspaceID)
      return .notFound(workspaceID)
    case .planned(let plan):
      return deleteWorkspace(
        using: plan,
        confirmation: confirmation,
        removeTerminalContextProviders: removeTerminalContextProviders,
        didActivateSelectedWorkspace: didActivateSelectedWorkspace,
        didDeleteWorkspace: didDeleteWorkspace
      )
    }
  }

  private func deleteWorkspace(
    using plan: WorkspaceDeletionPlan,
    confirmation: ActionDispatchConfirmation,
    removeTerminalContextProviders: @MainActor (PaneContentID) -> Void,
    didActivateSelectedWorkspace: @MainActor () -> Void,
    didDeleteWorkspace: @MainActor () -> Void
  ) -> WorkspaceDeletionRuntimeResult {
    if case .none = confirmation {
      clearDeletionPrompts(for: plan.workspaceID)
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
        clearDeletionPrompts(for: plan.workspaceID)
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
      removeTerminalContextProviders(paneID)
    }
    workspaceStore.workspaces
      .first { $0.id == plan.workspaceID }?
      .tabStore
      .closeTabsForWorkspaceDeletion()
    clearDeletionPrompts(for: plan.workspaceID)
    return commitDeletion(
      plan,
      didActivateSelectedWorkspace: didActivateSelectedWorkspace,
      didDeleteWorkspace: didDeleteWorkspace
    )
  }

  private func commitDeletion(
    _ plan: WorkspaceDeletionPlan,
    didActivateSelectedWorkspace: @MainActor () -> Void,
    didDeleteWorkspace: @MainActor () -> Void
  ) -> WorkspaceDeletionRuntimeResult {
    switch workspaceStore.commitDeletion(plan) {
    case .deleted(let workspaceID, let selectedWorkspaceID):
      activateSelectedWorkspace()
      didActivateSelectedWorkspace()
      didDeleteWorkspace()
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

  private func clearDeletionPrompts(for workspaceID: WorkspaceID) {
    workspaceDeletionConfirmedPrompts[workspaceID] = nil
    workspaceDeletionPendingPrompts[workspaceID] = nil
  }
}

extension TerminalCloseReason {
  fileprivate var isUserConfirmed: Bool {
    if case .userConfirmed = self {
      return true
    }
    return false
  }
}

extension IbudoRuntime {
  func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    workspacePaneRuntimeCoordinator.selectedBonsplitSurface()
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

  @discardableResult
  func deleteWorkspace(
    _ id: WorkspaceID,
    confirmation: ActionDispatchConfirmation = .none
  ) -> WorkspaceDeletionRuntimeResult {
    workspacePaneRuntimeCoordinator.deleteWorkspace(
      id,
      confirmation: confirmation,
      removeTerminalContextProviders: { paneID in
        removeTerminalContextProviders(for: paneID)
      },
      didActivateSelectedWorkspace: {
        scheduleFilePreviewRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        scheduleGitFocusedRepoRuntimeReconcile()
      },
      didDeleteWorkspace: {
        scheduleFilePreviewRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        scheduleGitFocusedRepoRuntimeReconcile()
        scheduleBrowserRuntimeReconcile()
      }
    )
  }

  func terminalProcessDidExit(
    _ paneContentID: PaneContentID,
    status: TerminalProcessExitStatus
  ) {
    workspacePaneRuntimeCoordinator.terminalProcessDidExit(paneContentID, status: status)
  }

  func terminalProcessDidExit(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport
  ) {
    workspacePaneRuntimeCoordinator.terminalProcessDidExit(paneContentID, report: report)
  }

}
