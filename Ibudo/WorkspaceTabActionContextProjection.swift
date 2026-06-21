import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation

@MainActor
public final class BonsplitWorkspaceTabSurfaceRegistry {
  public init() {}

  private var surfaces: [WorkspaceTabID: BonsplitWorkspaceTabSurface] = [:]
  private var dispatchActionCallback:
    (@MainActor (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult)?
  private var refreshViewMenuAvailabilityCallback: (() -> Void)?

  func surface(for tabID: WorkspaceTabID) -> BonsplitWorkspaceTabSurface? {
    surfaces[tabID]
  }

  func bindRefreshViewMenuAvailabilityCallback(
    _ callback: @escaping () -> Void
  ) {
    refreshViewMenuAvailabilityCallback = callback
  }

  func bindDispatchAction(
    _ callback:
      @escaping @MainActor (
        ActionRequest, ActionDispatchConfirmation
      ) -> ActionDispatchResult
  ) {
    dispatchActionCallback = callback
  }

  func refreshViewMenuAvailability() {
    refreshViewMenuAvailabilityCallback?()
  }

  func dispatch(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    dispatchActionCallback?(request, confirmation)
      ?? .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
  }

  func register(_ surface: BonsplitWorkspaceTabSurface, for tabID: WorkspaceTabID) {
    surfaces[tabID] = surface
  }

  func transitionSelection(to selectedTabID: WorkspaceTabID, activeTabIDs: Set<WorkspaceTabID>) {
    for (tabID, surface) in surfaces {
      surface.setActive(tabID == selectedTabID && activeTabIDs.contains(tabID))
    }
    surfaces = surfaces.filter { activeTabIDs.contains($0.key) }
  }

  func unregisterMissing(activeTabIDs: Set<WorkspaceTabID>) {
    for (tabID, surface) in surfaces where !activeTabIDs.contains(tabID) {
      surface.setActive(false)
    }
    surfaces = surfaces.filter { activeTabIDs.contains($0.key) }
  }
}

@MainActor
extension WorkspaceTabStore {
  func workspaceTabContext(for id: WorkspaceTabID) -> WorkspaceTabContext? {
    guard let tab = tabs.first(where: { $0.id == id }) else {
      return nil
    }

    return WorkspaceTabContext(
      id: tab.id,
      index: tab.displayIndex,
      title: tab.projectedTitle
    )
  }

  func selectedWorkspaceTabContext() -> WorkspaceTabContext? {
    guard let selectedTab else {
      return nil
    }

    return WorkspaceTabContext(
      id: selectedTab.id,
      index: selectedTab.displayIndex,
      title: selectedTab.projectedTitle
    )
  }

  func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let tab = selectedTab
    return ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspaceTab: selectedWorkspaceTabContext(),
      focusedPane: focusedPaneContext(for: tab),
      lastTerminalLikePane: lastTerminalLikePaneContext(for: tab),
      activePanelMode: tab?.sidebarState.activeMode
    )
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    let tab = tabs.first { $0.id == tabID }
    return ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspaceTab: workspaceTabContext(for: tabID),
      focusedPane: focusedPaneContext(for: tab),
      lastTerminalLikePane: lastTerminalLikePaneContext(for: tab),
      activePanelMode: tab?.sidebarState.activeMode
    )
  }

  func workspaceTabStripModel() -> WorkspaceTabStripModel {
    WorkspaceTabStripModel(
      tabs: tabs.map {
        WorkspaceTabStripItem(
          id: $0.id,
          index: $0.displayIndex,
          title: $0.projectedTitle,
          isSelected: $0.id == selectedTabID
        )
      },
      selectedTabID: selectedTabID
    )
  }
}

private func focusedPaneContext(for tab: WorkspaceTabRecord?) -> PaneActionContext? {
  guard
    let tab,
    let paneID = tab.focusState.focusedPaneContentID,
    let pane = tab.paneContents.first(where: { $0.id == paneID })
  else {
    return nil
  }

  return PaneActionContext(
    id: pane.id,
    index: pane.displayIndex,
    kind: pane.kind,
    title: pane.effectiveTitle,
    localCWD: pane.terminalContext?.effectiveCWD
  )
}

private func lastTerminalLikePaneContext(
  for tab: WorkspaceTabRecord?
) -> TerminalLikeActionContext? {
  guard
    let tab,
    let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
    let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind.isTerminalLike })
  else {
    return nil
  }

  return TerminalLikeActionContext(
    id: pane.id,
    localCWD: pane.terminalContext?.effectiveCWD
  )
}

@MainActor
@Observable
public final class WorkspaceTabActionContextProjection {
  public private(set) var model: WorkspaceTabStripModel
  public private(set) var viewMenuAvailabilityRevision = 0
  private let selectedTabStore: @MainActor () -> WorkspaceTabStore
  private let tabStoreForTab: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?
  private weak var paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording?
  private let bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let paneContentRenderer: PaneContentRenderer?
  private let terminalRuntimeBootstrap: TerminalRuntimeBootstrap?
  private let confirmAction: ActionConfirmationRequester?
  private let onSessionLayoutChanged: (() -> Void)?
  private let onSessionFocusChanged: (() -> Void)?

  public init(
    workspaceTabStore: WorkspaceTabStore,
    paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil,
    bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry =
      BonsplitWorkspaceTabSurfaceRegistry(),
    paneContentRenderer: PaneContentRenderer? = nil,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    confirmAction: ActionConfirmationRequester? = nil,
    onSessionLayoutChanged: (() -> Void)? = nil,
    onSessionFocusChanged: (() -> Void)? = nil,
    dispatchAction:
      @escaping @MainActor (
        ActionRequest, ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable", diagnosticCode: "dispatch_unavailable"))
      }
  ) {
    self.selectedTabStore = { workspaceTabStore }
    self.tabStoreForTab = { tabID in
      workspaceTabStore.tabs.contains(where: { $0.id == tabID }) ? workspaceTabStore : nil
    }
    self.paneLayoutLifecycleRecorder = paneLayoutLifecycleRecorder
    self.bonsplitSurfaceRegistry = bonsplitSurfaceRegistry
    self.paneContentRenderer = paneContentRenderer
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.confirmAction = confirmAction
    self.onSessionLayoutChanged = onSessionLayoutChanged
    self.onSessionFocusChanged = onSessionFocusChanged
    self.model = workspaceTabStore.workspaceTabStripModel()
    self.bonsplitSurfaceRegistry.bindDispatchAction(dispatchAction)
    self.bonsplitSurfaceRegistry.bindRefreshViewMenuAvailabilityCallback { [weak self] in
      self?.refreshViewMenuAvailability()
    }
  }

  public init(
    selectedTabStore: @escaping @MainActor () -> WorkspaceTabStore,
    tabStoreForTab: @escaping @MainActor (WorkspaceTabID) -> WorkspaceTabStore? = { _ in nil },
    paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil,
    bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry =
      BonsplitWorkspaceTabSurfaceRegistry(),
    paneContentRenderer: PaneContentRenderer? = nil,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap? = nil,
    confirmAction: ActionConfirmationRequester? = nil,
    onSessionLayoutChanged: (() -> Void)? = nil,
    onSessionFocusChanged: (() -> Void)? = nil,
    dispatchAction:
      @escaping @MainActor (
        ActionRequest, ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable", diagnosticCode: "dispatch_unavailable"))
      }
  ) {
    self.selectedTabStore = selectedTabStore
    self.tabStoreForTab = tabStoreForTab
    self.paneLayoutLifecycleRecorder = paneLayoutLifecycleRecorder
    self.bonsplitSurfaceRegistry = bonsplitSurfaceRegistry
    self.paneContentRenderer = paneContentRenderer
    self.terminalRuntimeBootstrap = terminalRuntimeBootstrap
    self.confirmAction = confirmAction
    self.onSessionLayoutChanged = onSessionLayoutChanged
    self.onSessionFocusChanged = onSessionFocusChanged
    self.model = selectedTabStore().workspaceTabStripModel()
    self.bonsplitSurfaceRegistry.bindDispatchAction(dispatchAction)
    self.bonsplitSurfaceRegistry.bindRefreshViewMenuAvailabilityCallback { [weak self] in
      self?.refreshViewMenuAvailability()
    }
  }

  public func dispatchWorkspaceTabAction(
    _ request: ActionRequest,
    focusedWindowID: String? = nil,
    actionDispatcher:
      @MainActor @escaping (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    let context = selectedTabStore().actionContext(focusedWindowID: focusedWindowID)
    let result = actionDispatcher(request, context)

    if request.id.rawValue.hasPrefix("workspace_tab.") {
      refresh()
      refreshViewMenuAvailability()
    }

    return result
  }

  public func refreshViewMenuAvailability() {
    viewMenuAvailabilityRevision &+= 1
  }

  public func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    selectedTabStore().actionContext(focusedWindowID: focusedWindowID)
  }

  public func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    (tabStoreForTab(tabID) ?? selectedTabStore()).actionContext(
      tabID: tabID,
      focusedWindowID: focusedWindowID
    )
  }

  public func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    bonsplitSurface(for: selectedTabStore().selectedTabID)
  }

  public func bonsplitSurface(for tabID: WorkspaceTabID) -> BonsplitWorkspaceTabSurface? {
    if let surface = bonsplitSurfaceRegistry.surface(for: tabID) {
      surface.setActive(tabID == selectedTabStore().selectedTabID)
      return surface
    }
    let workspaceTabStore = tabStoreForTab(tabID) ?? selectedTabStore()
    guard
      let tab = workspaceTabStore.tabs.first(where: { $0.id == tabID }),
      tab.layoutState.validationResult(contentIDs: tab.paneContents.map(\.id)) == .valid
    else {
      return nil
    }

    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: tab.id,
      layoutState: tab.layoutState,
      paneContents: tab.paneContents,
      reservePane: { [workspaceTabStore] sourcePaneContentID in
        workspaceTabStore.reservePlaceholderPaneIdentity(
          for: tab.id,
          inheritingFrom: sourcePaneContentID
        )
      },
      applySnapshot: {
        [
          workspaceTabStore,
          terminalRuntimeBootstrap,
          onSessionLayoutChanged,
          weak bonsplitSurfaceRegistry,
        ]
        snapshot,
        paneContent in
        let result = workspaceTabStore.applyBonsplitLayoutSnapshot(
          snapshot,
          to: tab.id,
          appendingPaneContent: paneContent
        )
        if case .applied = result {
          if let paneContent {
            terminalRuntimeBootstrap?.prepare(paneContent, in: tab.id)
          }
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
          onSessionLayoutChanged?()
        }
        return result
      },
      focusPaneContent: {
        [workspaceTabStore, onSessionFocusChanged, weak bonsplitSurfaceRegistry] paneID in
        let result = workspaceTabStore.focusPaneContent(paneID, in: tab.id)
        if case .focused = result {
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
          onSessionFocusChanged?()
        }
        if case .unchanged = result {
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
        }
        return result
      },
      preflightClosePaneContent: { [workspaceTabStore] paneID in
        workspaceTabStore.preflightClosePaneContent(paneID, in: tab.id)
      },
      closePaneContent: { [workspaceTabStore, weak bonsplitSurfaceRegistry] paneID in
        let result = workspaceTabStore.closePaneContent(paneID, in: tab.id)
        if case .closed = result {
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
        }
        return result
      },
      recordDirectCloseMutation: { [onSessionLayoutChanged] in
        onSessionLayoutChanged?()
      },
      recordIgnoredFocusCallback: { [workspaceTabStore] paneID, selectedSlotID in
        workspaceTabStore.recordIgnoredPaneFocusCallback(
          paneID: paneID,
          in: tab.id,
          selectedSlotID: selectedSlotID
        )
      },
      dispatchAction: { [weak bonsplitSurfaceRegistry] request, confirmation in
        bonsplitSurfaceRegistry?.dispatch(request, confirmation: confirmation)
          ?? .unavailable(
            ActionUnavailable(
              reason: "Action dispatch unavailable",
              diagnosticCode: "dispatch_unavailable"
            )
          )
      },
      confirmAction: confirmAction ?? { _, _ in false },
      layoutLifecycleRecorder: paneLayoutLifecycleRecorder,
      paneContentRenderer: paneContentRenderer
    )
    surface.setActive(tabID == selectedTabStore().selectedTabID)
    bonsplitSurfaceRegistry.register(surface, for: tabID)
    return surface
  }

  public func refresh() {
    let workspaceTabStore = selectedTabStore()
    let selectedTabID = workspaceTabStore.selectedTabID
    let activeTabIDs = Set(workspaceTabStore.tabs.map(\.id))
    bonsplitSurfaceRegistry.transitionSelection(to: selectedTabID, activeTabIDs: activeTabIDs)
    model = workspaceTabStore.workspaceTabStripModel()
  }
}
