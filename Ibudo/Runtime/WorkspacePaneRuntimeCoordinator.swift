import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
final class WorkspacePaneRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let workspaceRuntimeAccess: WorkspaceRuntimeAccess
  private let terminalRuntimeRegistry: TerminalRuntimeRegistry
  private let terminalRuntimeBootstrap: TerminalRuntimeBootstrap
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let paneKeyboardFocusState: PaneKeyboardFocusState
  private let workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  var onSelectedWorkspaceChanged: (@MainActor () -> Void)?

  init(
    workspaceStore: WorkspaceStore,
    workspaceRuntimeAccess: WorkspaceRuntimeAccess,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    paneKeyboardFocusState: PaneKeyboardFocusState,
    workspaceProjectionInvalidationObserver: (@MainActor () -> Void)?
  ) {
    self.workspaceStore = workspaceStore
    self.workspaceRuntimeAccess = workspaceRuntimeAccess
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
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
    guard remoteServers.activeGraph == nil else {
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
    if paneContext.kind == .diff,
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
    if case .succeeded = result {
      sessionPersistenceCoordinator?.markViewStateDirty()
      if scheduleFileWatchReconcile { scheduleFileWatchSubscriptionReconcile() }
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
}
