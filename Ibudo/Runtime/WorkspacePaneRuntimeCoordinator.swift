import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoTerminalRuntime

private struct WorkspaceDeletionAttempt {
  let plan: WorkspaceDeletionPlan
  let confirmationPrefix = UUID().uuidString + ":"
}

private enum WorkspaceDeletionPreparation {
  case ready(WorkspaceDeletionAttempt)
  case result(WorkspaceDeletionRuntimeResult)
}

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
  private let terminateDetachedForwardedTerminal: (@MainActor (PaneContentID) -> Void)?
  private let requiresManagedSSHDeletionConfirmation: Bool
  var onSelectedWorkspaceChanged: (@MainActor () -> Void)?
  private var workspaceDeletionPendingPrompts:
    [WorkspaceID: [PaneContentID: ActionConfirmationID]] = [:]
  private var workspaceDeletionAttempts: [WorkspaceID: WorkspaceDeletionAttempt] = [:]

  init(
    workspaceStore: WorkspaceStore,
    workspaceRuntimeAccess: WorkspaceRuntimeAccess,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap,
    terminalExitRouter: TerminalExitRouter,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    paneKeyboardFocusState: PaneKeyboardFocusState,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?,
    terminateDetachedForwardedTerminal: (@MainActor (PaneContentID) -> Void)? = nil,
    requiresManagedSSHDeletionConfirmation: Bool = false
  ) {
    self.workspaceStore = workspaceStore
    self.workspaceRuntimeAccess = workspaceRuntimeAccess
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.terminalExitRouter = terminalExitRouter
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.paneKeyboardFocusState = paneKeyboardFocusState
    self.workspaceProjectionInvalidationObserver = workspaceProjectionInvalidationObserver
    self.requiresManagedSSHDeletionConfirmation = requiresManagedSSHDeletionConfirmation
    self.terminateDetachedForwardedTerminal = terminateDetachedForwardedTerminal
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
    let previousWorkspaceID = workspaceStore.selectedWorkspaceID
    let result = workspaceStore.createWorkspace(
      name: name, id: SessionPersistenceCoordinator.replayID("new_workspace_id").map { WorkspaceID($0) },
      tabID: SessionPersistenceCoordinator.replayID("new_tab_id").map { WorkspaceTabID($0) },
      paneID: SessionPersistenceCoordinator.replayID("new_pane_id").map { PaneContentID($0) },
      slotID: SessionPersistenceCoordinator.replayID("new_slot_id").map { PaneSlotID($0) })
    activateSelectedWorkspace(previousWorkspaceID: previousWorkspaceID)
    didActivateSelectedWorkspace()
    return result
  }

  func selectWorkspace(
    _ id: WorkspaceID,
    didActivateSelectedWorkspace: @MainActor () -> Void
  ) -> WorkspaceStoreSelectResult {
    let previousWorkspaceID = workspaceStore.selectedWorkspaceID
    let result = workspaceStore.selectWorkspace(id)
    if case .selected = result {
      activateSelectedWorkspace(previousWorkspaceID: previousWorkspaceID)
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
    if let busy = deletionInProgressResult(id) { return busy }
    switch prepareDeletion(id, confirmation: confirmation) {
    case .result(let result): return result
    case .ready(let attempt):
      let plan = attempt.plan
      if !SessionPersistenceCoordinator.replayingAcknowledgedClose,
        let paneID = managedSSHPaneIDs(in: id).first
      {
        return unconfirmedManagedClose(plan, paneID: paneID)
      }
      return commitDeletion(
        plan, removeTerminalContextProviders: removeTerminalContextProviders,
        didActivateSelectedWorkspace: didActivateSelectedWorkspace,
        didDeleteWorkspace: didDeleteWorkspace)
    }
  }

  func deleteWorkspaceAcknowledged(
    _ id: WorkspaceID,
    confirmation: ActionDispatchConfirmation,
    removeTerminalContextProviders: @MainActor (PaneContentID) -> Void,
    didActivateSelectedWorkspace: @MainActor () -> Void,
    didDeleteWorkspace: @MainActor () -> Void,
    canCommit: @MainActor () -> Bool = { true }
  ) async -> WorkspaceDeletionRuntimeResult {
    let closeState = workspaceStore.workspaces.first { $0.id == id }?.tabStore.managedSSHCloseState
    if let busy = deletionInProgressResult(id) { return busy }
    let attempt: WorkspaceDeletionAttempt
    switch prepareDeletion(id, confirmation: confirmation) {
    case .result(let result): return result
    case .ready(let prepared): attempt = prepared
    }
    let plan = attempt.plan
    let paneIDs = managedSSHPaneIDs(in: id)
    let targets = Set(plan.paneContentIDs)
    closeState?.begin(.workspace, covering: targets, managedPaneIDs: paneIDs)
    defer { closeState?.end(.workspace, covering: targets, managedPaneIDs: paneIDs) }
    if let firstPaneID = paneIDs.first {
      let selectedWorkspaceID = workspaceStore.selectedWorkspaceID
      guard let store = workspaceStore.workspaces.first(where: { $0.id == id })?.tabStore else {
        return .stalePlan(id)
      }
      let tabs = store.tabs
      do {
        try Task.checkCancellation()
        try await terminalRuntimeBootstrap.closeManagedSSH(paneIDs: paneIDs)
        try Task.checkCancellation()
      } catch {
        return unconfirmedManagedClose(plan, paneID: firstPaneID, error: error)
      }
      guard canCommit(), selectedWorkspaceID == workspaceStore.selectedWorkspaceID,
        deletionPlanIsCurrent(plan),
        tabs.allSatisfy({ ManagedSSHExplicitClose.layoutIsCurrent($0, in: store) })
      else {
        resetDeletionState(for: id)
        return .stalePlan(id)
      }
      switch prepareDeletion(using: attempt, confirmation: confirmation) {
      case .result(let result): return result
      case .ready: break
      }
    }
    return commitDeletion(
      plan, removeTerminalContextProviders: removeTerminalContextProviders,
      didActivateSelectedWorkspace: didActivateSelectedWorkspace,
      didDeleteWorkspace: didDeleteWorkspace)
  }

  private func deletionInProgressResult(_ id: WorkspaceID) -> WorkspaceDeletionRuntimeResult? {
    guard let store = workspaceStore.workspaces.first(where: { $0.id == id })?.tabStore else {
      return nil
    }
    let closeState = store.managedSSHCloseState
    // Tabs or splits made while the earlier deletion runs leave panes it will not delete.
    let paneIDs = store.tabs.flatMap(\.paneContents).map(\.id)
    if closeState.covers(.workspace), closeState.coveredPaneIDs.isSuperset(of: paneIDs) {
      return .alreadyClosing
    }
    return closeState.coveredPaneIDs.isEmpty ? nil : .closeInProgress
  }

  func managedSSHPaneIDs(in workspaceID: WorkspaceID) -> Set<PaneContentID> {
    let panes =
      workspaceStore.workspaces.first { $0.id == workspaceID }?.tabStore.tabs
      .flatMap(\.paneContents) ?? []
    return terminalRuntimeBootstrap.managedSSHPaneIDs(in: Set(panes.map(\.id)))
      .union(ManagedSSHExplicitClose.persistedPaneIDs(in: panes))
  }

  private func unconfirmedManagedClose(
    _ plan: WorkspaceDeletionPlan, paneID: PaneContentID, error: Error? = nil
  ) -> WorkspaceDeletionRuntimeResult {
    workspaceStore.recordDeleteBlocked(
      for: plan.workspaceID,
      diagnosticCode: (error as? ManagedSSHConnectionRuntime.CloseFailure)?.code
        ?? "managed_ssh_close_unconfirmed")
    return .failed(TerminalRuntimeFailure(code: .terminalRuntimeUnavailable, paneContentID: paneID))
  }

  private func prepareDeletion(
    _ id: WorkspaceID, confirmation: ActionDispatchConfirmation
  ) -> WorkspaceDeletionPreparation {
    let attempt: WorkspaceDeletionAttempt
    switch confirmation {
    case .none:
      resetDeletionState(for: id)
      switch workspaceStore.deletionPlan(for: id) {
      case .protectedDefault(let workspaceID):
        return .result(.protectedDefault(workspaceID))
      case .notFound(let workspaceID):
        return .result(.notFound(workspaceID))
      case .planned(let newPlan):
        for paneID in terminalPaneIDs(in: newPlan) {
          terminalRuntimeRegistry.resetUserClosePreflight(paneID)
        }
        attempt = WorkspaceDeletionAttempt(plan: newPlan)
        workspaceDeletionAttempts[id] = attempt
      }
    case .confirmed:
      if SessionPersistenceCoordinator.replayingWorkspaceDeletion {
        // Replay revalidated the contents of the originally confirmed deletion.
        guard case .planned(let plan) = workspaceStore.deletionPlan(for: id) else {
          return .result(.stalePlan(id))
        }
        return .ready(WorkspaceDeletionAttempt(plan: plan))
      }
      guard let pending = workspaceDeletionAttempts[id] else { return .result(.stalePlan(id)) }
      attempt = pending
    }

    return prepareDeletion(using: attempt, confirmation: confirmation)
  }

  private func prepareDeletion(
    using attempt: WorkspaceDeletionAttempt,
    confirmation: ActionDispatchConfirmation
  ) -> WorkspaceDeletionPreparation {
    let plan = attempt.plan
    let terminalConfirmation: ActionDispatchConfirmation
    switch confirmation {
    case .none:
      terminalConfirmation = .none
    case .confirmed(let id):
      guard id.hasPrefix(attempt.confirmationPrefix) else {
        return .result(.stalePlan(plan.workspaceID))
      }
      terminalConfirmation = .confirmed(String(id.dropFirst(attempt.confirmationPrefix.count)))
    }
    guard deletionPlanIsCurrent(plan) else {
      resetDeletionState(for: plan.workspaceID)
      return .result(.stalePlan(plan.workspaceID))
    }

    var pendingPrompts = workspaceDeletionPendingPrompts[plan.workspaceID] ?? [:]
    let terminalPaneIDs = terminalPaneIDs(in: plan)
    var firstPrompt: ActionConfirmationPrompt?
    var firstFailure: TerminalRuntimeFailure?

    for paneID in terminalPaneIDs {
      let closeReason = terminalCloseReason(
        for: terminalConfirmation,
        paneID: paneID,
        pendingPrompts: pendingPrompts
      )
      switch terminalRuntimeRegistry.preflightUserClose(paneID, reason: closeReason) {
      case .closed, .notRunning:
        pendingPrompts[paneID] = nil
      case .requiresConfirmation(let prompt):
        pendingPrompts[paneID] = prompt.id
        firstPrompt = firstPrompt ?? prompt
      case .failed(let failure):
        firstFailure = firstFailure ?? failure
      }
    }
    workspaceDeletionPendingPrompts[plan.workspaceID] = pendingPrompts

    if let failure = firstFailure {
      resetDeletionState(for: plan.workspaceID)
      workspaceStore.recordDeleteBlocked(
        for: plan.workspaceID,
        diagnosticCode: "terminal_close_failed"
      )
      return .result(.failed(failure))
    }
    if let prompt = firstPrompt {
      workspaceStore.recordDeleteBlocked(
        for: plan.workspaceID,
        diagnosticCode: "terminal_close_requires_confirmation"
      )
      return .result(
        .requiresConfirmation(
          ActionConfirmationPrompt(
            id: attempt.confirmationPrefix + prompt.id,
            title: prompt.title,
            message: prompt.message,
            destructive: prompt.destructive
          )))
    }

    if requiresManagedSSHDeletionConfirmation, case .none = terminalConfirmation,
      !managedSSHPaneIDs(in: plan.workspaceID).isEmpty
    {
      return .result(.requiresConfirmation(ActionConfirmationPrompt(
        id: attempt.confirmationPrefix + "managed-ssh",
        title: "Delete Workspace?",
        message: "This ends the managed SSH sessions in this workspace.",
        destructive: true)))
    }

    return .ready(attempt)
  }

  private func commitDeletion(
    _ plan: WorkspaceDeletionPlan,
    removeTerminalContextProviders: @MainActor (PaneContentID) -> Void,
    didActivateSelectedWorkspace: @MainActor () -> Void,
    didDeleteWorkspace: @MainActor () -> Void
  ) -> WorkspaceDeletionRuntimeResult {
    guard deletionPlanIsCurrent(plan) else {
      resetDeletionState(for: plan.workspaceID)
      return .stalePlan(plan.workspaceID)
    }
    let terminalPaneIDs = terminalPaneIDs(in: plan)
    let managedViewers = terminateDetachedForwardedTerminal == nil
      ? [] : managedSSHPaneIDs(in: plan.workspaceID)
    let previousWorkspaceID = workspaceStore.selectedWorkspaceID
    let commitResult = workspaceStore.commitDeletionClosingTabs(plan)
    guard case .deleted = commitResult else {
      resetDeletionState(for: plan.workspaceID)
      return deletionRuntimeResult(from: commitResult)
    }

    for paneID in terminalPaneIDs {
      if !terminalRuntimeRegistry.commitUserClose(paneID) {
        terminateDetachedForwardedTerminal?(paneID)
      }
      terminalRuntimeRegistry.destroy(paneID)
      removeTerminalContextProviders(paneID)
    }
    for paneID in managedViewers {
      terminalRuntimeRegistry.destroy(paneID)
    }
    clearDeletionState(for: plan.workspaceID)
    return finishDeletion(
      commitResult,
      previousWorkspaceID: previousWorkspaceID,
      didActivateSelectedWorkspace: didActivateSelectedWorkspace,
      didDeleteWorkspace: didDeleteWorkspace
    )
  }

  private func finishDeletion(
    _ result: WorkspaceDeletionCommitResult,
    previousWorkspaceID: WorkspaceID,
    didActivateSelectedWorkspace: @MainActor () -> Void,
    didDeleteWorkspace: @MainActor () -> Void
  ) -> WorkspaceDeletionRuntimeResult {
    switch result {
    case .deleted(let workspaceID, let selectedWorkspaceID):
      activateSelectedWorkspace(previousWorkspaceID: previousWorkspaceID)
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

  private func activateSelectedWorkspace(previousWorkspaceID: WorkspaceID) {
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
    if workspaceStore.selectedWorkspaceID != previousWorkspaceID {
      onSelectedWorkspaceChanged?()
    }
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
      .filter { pane in
        let canClose =
          terminateDetachedForwardedTerminal == nil ? pane.kind.isTerminalLike : pane.kind == .terminal
        return plannedPaneIDs.contains(pane.id) && canClose
      }
      .map(\.id)
  }

  private func deletionPlanIsCurrent(_ plan: WorkspaceDeletionPlan) -> Bool {
    guard let workspace = workspaceStore.workspaces.first(where: { $0.id == plan.workspaceID })
    else {
      return false
    }
    return workspace.tabStore.tabs.map(\.id) == plan.workspaceTabIDs
      && workspace.tabStore.tabs.flatMap(\.paneContents).map(\.id) == plan.paneContentIDs
  }

  private func terminalCloseReason(
    for confirmation: ActionDispatchConfirmation,
    paneID: PaneContentID,
    pendingPrompts: [PaneContentID: ActionConfirmationID]
  ) -> TerminalCloseReason {
    switch confirmation {
    case .none:
      return .userRequested
    case .confirmed(let confirmationID) where pendingPrompts[paneID] == confirmationID:
      return .userConfirmed(confirmationID)
    case .confirmed:
      return .userRequested
    }
  }

  private func resetDeletionState(for workspaceID: WorkspaceID) {
    if let plan = workspaceDeletionAttempts[workspaceID]?.plan {
      for paneID in terminalPaneIDs(in: plan) {
        terminalRuntimeRegistry.resetUserClosePreflight(paneID)
      }
    }
    clearDeletionState(for: workspaceID)
  }

  private func clearDeletionState(for workspaceID: WorkspaceID) {
    workspaceDeletionPendingPrompts[workspaceID] = nil
    workspaceDeletionAttempts[workspaceID] = nil
  }

  private func deletionRuntimeResult(
    from result: WorkspaceDeletionCommitResult
  ) -> WorkspaceDeletionRuntimeResult {
    switch result {
    case .deleted(let workspaceID, let selectedWorkspaceID):
      return .deleted(workspaceID, selectedWorkspaceID: selectedWorkspaceID)
    case .protectedDefault(let workspaceID):
      return .protectedDefault(workspaceID)
    case .notFound(let workspaceID):
      return .notFound(workspaceID)
    case .stalePlan(let workspaceID), .cleanupIncomplete(let workspaceID):
      return .stalePlan(workspaceID)
    }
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
    guard remoteServers.activeGraph == nil || isNativeComposerWindow(context) else {
      return .unavailable(
        ActionUnavailable(
          reason: "This Mac's workspace is not displayed.",
          diagnosticCode: "local_workspace_not_displayed"))
    }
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
    if paneContext.kind == .changes,
      paneHasKeyboardFocus(paneID, tabID: tabID, context: focusContext)
    {
      return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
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
    refreshActionContextProjectionWithoutCommandPaletteRefresh()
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

  func refreshActionContextProjectionWithoutCommandPaletteRefresh() {
    observeOwnerComposerTabs()
    terminalMetadataCoordinator.retryPendingNotifications()
    workspaceProjectionInvalidationObserver?()
    scheduleFileTreeRuntimeReconcile()
    scheduleGitFocusedRepoRuntimeReconcile()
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
        refreshSSHProfilePaneProjection()
      },
      didDeleteWorkspace: {
        scheduleFilePreviewRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        scheduleGitFocusedRepoRuntimeReconcile()
        scheduleBrowserRuntimeReconcile()
        scheduleDiffRuntimeReconcile()
      }
    )
  }

  @discardableResult
  func deleteWorkspaceAcknowledged(
    _ id: WorkspaceID,
    confirmation: ActionDispatchConfirmation = .none
  ) async -> WorkspaceDeletionRuntimeResult {
    await workspacePaneRuntimeCoordinator.deleteWorkspaceAcknowledged(
      id,
      confirmation: confirmation,
      removeTerminalContextProviders: { paneID in
        removeTerminalContextProviders(for: paneID)
      },
      didActivateSelectedWorkspace: {
        scheduleFilePreviewRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        scheduleGitFocusedRepoRuntimeReconcile()
        refreshSSHProfilePaneProjection()
      },
      didDeleteWorkspace: {
        scheduleFilePreviewRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        scheduleGitFocusedRepoRuntimeReconcile()
        scheduleBrowserRuntimeReconcile()
        scheduleDiffRuntimeReconcile()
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
