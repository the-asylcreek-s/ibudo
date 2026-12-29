import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation

@MainActor
public final class BonsplitWorkspaceTabSurfaceRegistry {
  private let statusStore: PaneStatusStore

  public init(statusStore: PaneStatusStore = .shared) {
    self.statusStore = statusStore
    statusStore.observe(self) { [weak self] paneID, status in
      self?.surfaces.values.forEach { $0.setStatusGlyph(status.indicator, for: paneID) }
    }
    SSHPaneConnectionStatusCenter.shared.observe(self) { [weak self] _, _ in
      self?.refreshSSHAttention()
    }
  }

  /// Finds the SSH pane a browser page comes through, which can be in another tab.
  var workspaceStore: @MainActor () -> WorkspaceStore? = { nil }

  func refreshSSHAttention() {
    surfaces.values.forEach(refreshSSHAttention)
  }

  private func refreshSSHAttention(on surface: BonsplitWorkspaceTabSurface) {
    guard let store = workspaceStore() else { return surface.refreshSSHAttention() }
    surface.refreshSSHAttention(ofPagesThrough: store.sshAttention)
  }

  private var surfaces: [WorkspaceTabID: BonsplitWorkspaceTabSurface] = [:]
  private struct InstalledTabStore {
    weak var store: WorkspaceTabStore?
  }

  private var installedTabStores: [WorkspaceTabID: InstalledTabStore] = [:]
  private var dispatchActionCallback:
    (@MainActor (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult)?
  private var refreshViewMenuAvailabilityCallback: (() -> Void)?
  private var interactionFocusRealizedCallback: ((PaneContentID, String) -> Void)?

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

  func bindInteractionFocusRealized(
    _ callback: @escaping (PaneContentID, String) -> Void
  ) {
    interactionFocusRealizedCallback = callback
    for surface in surfaces.values {
      surface.bindInteractionFocusRealizedHandler(callback)
    }
  }

  func cancelPendingInteractionFocus() {
    for surface in surfaces.values {
      surface.cancelPendingInteractionFocus()
    }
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

  private func refreshTabDecorations(on surface: BonsplitWorkspaceTabSurface) {
    // Tabs created or rebuilt for a pane pick up its current status here.
    surface.refreshStatusGlyphs { [statusStore] in statusStore.status(for: $0).indicator }
    refreshSSHAttention(on: surface)
  }

  func register(_ surface: BonsplitWorkspaceTabSurface, for tabID: WorkspaceTabID) {
    surfaces[tabID] = surface
    if let tab = installedTabStores[tabID]?.store?.tabs.first(where: { $0.id == tabID }) {
      surface.installRestoredTab(tab)
      surface.suppressUnchangedGeometryAfterInstall()
    }
    refreshTabDecorations(on: surface)
    surface.bindInteractionFocusRealizedHandler(interactionFocusRealizedCallback)
  }

  func transitionSelection(to selectedTabID: WorkspaceTabID, activeTabIDs: Set<WorkspaceTabID>) {
    for (tabID, surface) in surfaces {
      surface.setActive(tabID == selectedTabID && activeTabIDs.contains(tabID))
    }
    surfaces = surfaces.filter { activeTabIDs.contains($0.key) }
    pruneInstalledTabStores()
  }

  func installRestoredTabs(
    in workspaces: [WorkspaceRecord],
    previousTabStores: [WorkspaceTabID: WorkspaceTabStore],
    activeTabID: WorkspaceTabID?,
    only: Set<WorkspaceTabID>? = nil
  ) {
    let tabs = Dictionary(uniqueKeysWithValues: workspaces.flatMap { workspace in
      workspace.tabStore.tabs.map { ($0.id, (tab: $0, store: workspace.tabStore)) }
    })
    installedTabStores = tabs.mapValues { InstalledTabStore(store: $0.store) }
    for (id, surface) in surfaces {
      guard let entry = tabs[id], entry.store === previousTabStores[id] else {
        surface.retireFromLayout()
        surfaces[id] = nil
        continue
      }
      surface.setActive(id == activeTabID)
      // A batch leaves the surfaces of the tabs it did not touch as they are.
      if let only, !only.contains(id) { continue }
      surface.installRestoredTab(entry.tab)
      refreshTabDecorations(on: surface)
    }
  }

  func unregisterMissing(activeTabIDs: Set<WorkspaceTabID>) {
    for (tabID, surface) in surfaces where !activeTabIDs.contains(tabID) {
      surface.setActive(false)
    }
    surfaces = surfaces.filter { activeTabIDs.contains($0.key) }
    pruneInstalledTabStores()
  }

  private func pruneInstalledTabStores() {
    installedTabStores = installedTabStores.filter { id, reference in
      reference.store?.tabs.contains { $0.id == id } == true
    }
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
      title: tab.actionContextTitle
    )
  }

  func selectedWorkspaceTabContext() -> WorkspaceTabContext? {
    guard let selectedTab else {
      return nil
    }

    return WorkspaceTabContext(
      id: selectedTab.id,
      index: selectedTab.displayIndex,
      title: selectedTab.actionContextTitle
    )
  }

  func actionContext(
    focusedWindowID: String? = nil,
    workspace: WorkspaceActionContext? = nil,
    terminalContextProviders: TerminalContextProviderStoreSnapshot = TerminalContextProviderStore()
      .snapshot()
  ) -> ActionContextSnapshot {
    let tab = selectedTab
    let paneContext = selectedOrCurrentPaneContext(
      for: tab,
      workspaceID: workspace?.id ?? WorkspaceStore.defaultWorkspaceID,
      terminalContextProviders: terminalContextProviders
    )
    return ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      workspaceTab: selectedWorkspaceTabContext(),
      keyboardOwnerPane: nil,
      selectedPane: paneContext,
      deliveryTargetPane: paneContext,
      lastTerminalLikePane: lastTerminalLikePaneContext(
        for: tab,
        workspaceID: workspace?.id ?? WorkspaceStore.defaultWorkspaceID,
        terminalContextProviders: terminalContextProviders
      ),
      activePanelMode: activePanelMode(for: tab)
    )
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil,
    workspace: WorkspaceActionContext? = nil,
    terminalContextProviders: TerminalContextProviderStoreSnapshot = TerminalContextProviderStore()
      .snapshot()
  ) -> ActionContextSnapshot {
    let tab = tabs.first { $0.id == tabID }
    let paneContext = selectedOrCurrentPaneContext(
      for: tab,
      workspaceID: workspace?.id ?? WorkspaceStore.defaultWorkspaceID,
      terminalContextProviders: terminalContextProviders
    )
    return ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      workspaceTab: workspaceTabContext(for: tabID),
      keyboardOwnerPane: nil,
      selectedPane: paneContext,
      deliveryTargetPane: paneContext,
      lastTerminalLikePane: lastTerminalLikePaneContext(
        for: tab,
        workspaceID: workspace?.id ?? WorkspaceStore.defaultWorkspaceID,
        terminalContextProviders: terminalContextProviders
      ),
      activePanelMode: activePanelMode(for: tab)
    )
  }

  func workspaceTabStripModel() -> WorkspaceTabStripModel {
    WorkspaceTabStripModel(
      tabs: visibleTabs.map {
        WorkspaceTabStripItem(
          id: $0.id,
          index: $0.displayIndex,
          title: $0.actionContextTitle,
          isSelected: $0.id == selectedTabID
        )
      },
      selectedTabID: selectedTabID
    )
  }
}

@MainActor
extension WorkspaceStore {
  func workspaceSwitcherModel() -> WorkspaceSwitcherModel {
    WorkspaceSwitcherModel(
      localWorkspaces: workspaces.map {
        WorkspaceSwitcherSection.Workspace(
          id: $0.id, name: $0.name, isDefault: $0.isDefault,
          paneIDs: $0.tabStore.tabs.flatMap(\.paneContents).map(\.id))
      },
      selectedWorkspaceID: selectedWorkspaceID
    )
  }

  func workspaceActionContext(containingTabID tabID: WorkspaceTabID) -> WorkspaceActionContext? {
    guard
      let owner = workspace(containingTabID: tabID),
      let workspace = workspaces.first(where: { $0.id == owner.workspaceID })
    else {
      return nil
    }

    return WorkspaceActionContext(
      id: workspace.id,
      index: workspace.displayIndex,
      name: workspace.name
    )
  }
}

private func selectedOrCurrentPaneContext(
  for tab: WorkspaceTabRecord?,
  workspaceID: WorkspaceID,
  terminalContextProviders: TerminalContextProviderStoreSnapshot
) -> PaneActionContext? {
  guard
    let tab,
    let paneID = tab.focusState.selectedPaneContentID,
    let pane = tab.paneContents.first(where: { $0.id == paneID })
  else {
    return nil
  }
  let resolvedTerminalContext =
    pane.kind.isTerminalLike
    ? TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: workspaceID,
      workspaceTabID: tab.id,
      providers: terminalContextProviders,
      now: Date()
    )
    : nil

  return PaneActionContext(
    id: pane.id,
    index: pane.displayIndex,
    kind: pane.kind,
    title: pane.effectiveTitle,
    localCWD: resolvedTerminalContext?.localCWD,
    remoteCWD: resolvedTerminalContext?.remoteCWD?.path,
    resolvedTerminalContext: resolvedTerminalContext
  )
}

private func activePanelMode(for tab: WorkspaceTabRecord?) -> PanelModeID? {
  guard let sidebarState = tab?.sidebarState, sidebarState.isVisible else {
    return nil
  }

  return sidebarState.activeMode
}

private func lastTerminalLikePaneContext(
  for tab: WorkspaceTabRecord?,
  workspaceID: WorkspaceID,
  terminalContextProviders: TerminalContextProviderStoreSnapshot
) -> TerminalLikeActionContext? {
  guard
    let tab,
    let paneID = tab.focusState.lastFocusedTerminalLikePaneContentID,
    let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind.isTerminalLike })
  else {
    return nil
  }
  let resolvedTerminalContext = TerminalContextResolver.resolve(
    pane: pane,
    workspaceID: workspaceID,
    workspaceTabID: tab.id,
    providers: terminalContextProviders,
    now: Date()
  )

  return TerminalLikeActionContext(
    id: pane.id,
    sourcePaneTitle: pane.effectiveTitle,
    sourcePaneIndex: pane.displayIndex,
    localCWD: resolvedTerminalContext.localCWD,
    remoteCWD: resolvedTerminalContext.remoteCWD?.path,
    resolvedTerminalContext: resolvedTerminalContext
  )
}

@MainActor
@Observable
public final class WorkspaceTabActionContextProjection {
  public private(set) var model: WorkspaceTabStripModel
  public private(set) var workspaceSwitcherModel: WorkspaceSwitcherModel?
  public private(set) var selectedComposerProjection: WorkspaceTabComposerProjection?
  /// Observable mirror of the selected tab's sidebar state, so toggles dispatched outside the view
  /// (control socket, palette) reach the window.
  public private(set) var selectedSidebarPresentation: RightSidebarPresentationState?
  public private(set) var viewMenuAvailabilityRevision = 0
  private var composerProjectionRevision = 0
  /// Lets transient pane state (such as a paste spinner) survive a surface being rebuilt.
  var onSurfaceCreated: @MainActor (BonsplitWorkspaceTabSurface, WorkspaceTabID) -> Void = { _, _ in }
  var composerCommentSourceIsAvailable: @MainActor (ComposerSourceComment, WorkspaceTabID) -> Bool = {
    comment, _ in comment.location.local != nil
  }
  /// The local server's installation ID, which scopes copied pane IDs.
  @ObservationIgnored var paneOwnerServerID: String?
  /// Sends the dividers the user moves; set once the runtime exists.
  @ObservationIgnored var arrangement: PaneArrangement?
  @ObservationIgnored var openInPopup: @MainActor (PaneContentID) -> Void = { _ in }
  private let selectedTabStore: @MainActor () -> WorkspaceTabStore
  private let tabStoreForTab: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?
  private let selectedWorkspaceContext: @MainActor () -> WorkspaceActionContext?
  private let workspaceContextForTabID: @MainActor (WorkspaceTabID) -> WorkspaceActionContext?
  private let terminalContextProviders: @MainActor () -> TerminalContextProviderStoreSnapshot
  private let workspaceSwitcherModelProvider: @MainActor () -> WorkspaceSwitcherModel?
  private weak var paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording?
  private let bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let sshProfileDisplayName: (UUID) -> String?
  private let paneContentRenderer: PaneContentRenderer?
  private let paneKeyboardOwner: (@MainActor (WorkspaceTabID) -> PaneContentID?)?
  private let confirmAction: ActionConfirmationRequester?
  private let onSessionLayoutChanged: (() -> Void)?
  private let onSessionFocusChanged: ((PaneContentID?) -> Void)?

  public init(
    workspaceTabStore: WorkspaceTabStore,
    paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil,
    bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry =
      BonsplitWorkspaceTabSurfaceRegistry(),
    sshProfileDisplayName: @escaping (UUID) -> String? = { _ in nil },
    paneContentRenderer: PaneContentRenderer? = nil,
    paneKeyboardOwner: (@MainActor (WorkspaceTabID) -> PaneContentID?)? = nil,
    confirmAction: ActionConfirmationRequester? = nil,
    onSessionLayoutChanged: (() -> Void)? = nil,
    onSessionFocusChanged: (() -> Void)? = nil,
    onSessionFocusTransition: ((PaneContentID?) -> Void)? = nil,
    selectedWorkspaceContext: @escaping @MainActor () -> WorkspaceActionContext? = { nil },
    workspaceContextForTabID:
      @escaping @MainActor (WorkspaceTabID) -> WorkspaceActionContext? = { _ in nil },
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot = {
      TerminalContextProviderStore().snapshot()
    },
    workspaceSwitcherModelProvider:
      @escaping @MainActor () -> WorkspaceSwitcherModel? = { nil },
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
    self.selectedWorkspaceContext = selectedWorkspaceContext
    self.workspaceContextForTabID = workspaceContextForTabID
    self.terminalContextProviders = terminalContextProviders
    self.workspaceSwitcherModelProvider = workspaceSwitcherModelProvider
    self.paneLayoutLifecycleRecorder = paneLayoutLifecycleRecorder
    self.bonsplitSurfaceRegistry = bonsplitSurfaceRegistry
    self.sshProfileDisplayName = sshProfileDisplayName
    self.paneContentRenderer = paneContentRenderer
    self.paneKeyboardOwner = paneKeyboardOwner
    self.confirmAction = confirmAction
    self.onSessionLayoutChanged = onSessionLayoutChanged
    self.onSessionFocusChanged = onSessionFocusTransition ?? { _ in onSessionFocusChanged?() }
    self.model = workspaceTabStore.workspaceTabStripModel()
    self.selectedComposerProjection = workspaceTabStore.selectedTabComposerProjection
    self.selectedSidebarPresentation = Self.sidebarPresentation(of: workspaceTabStore)
    self.workspaceSwitcherModel = workspaceSwitcherModelProvider()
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
    sshProfileDisplayName: @escaping (UUID) -> String? = { _ in nil },
    paneContentRenderer: PaneContentRenderer? = nil,
    paneKeyboardOwner: (@MainActor (WorkspaceTabID) -> PaneContentID?)? = nil,
    confirmAction: ActionConfirmationRequester? = nil,
    onSessionLayoutChanged: (() -> Void)? = nil,
    onSessionFocusChanged: (() -> Void)? = nil,
    onSessionFocusTransition: ((PaneContentID?) -> Void)? = nil,
    selectedWorkspaceContext: @escaping @MainActor () -> WorkspaceActionContext? = { nil },
    workspaceContextForTabID:
      @escaping @MainActor (WorkspaceTabID) -> WorkspaceActionContext? = { _ in nil },
    terminalContextProviders: @escaping @MainActor () -> TerminalContextProviderStoreSnapshot = {
      TerminalContextProviderStore().snapshot()
    },
    workspaceSwitcherModelProvider:
      @escaping @MainActor () -> WorkspaceSwitcherModel? = { nil },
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
    self.selectedWorkspaceContext = selectedWorkspaceContext
    self.workspaceContextForTabID = workspaceContextForTabID
    self.terminalContextProviders = terminalContextProviders
    self.workspaceSwitcherModelProvider = workspaceSwitcherModelProvider
    self.paneLayoutLifecycleRecorder = paneLayoutLifecycleRecorder
    self.bonsplitSurfaceRegistry = bonsplitSurfaceRegistry
    self.sshProfileDisplayName = sshProfileDisplayName
    self.paneContentRenderer = paneContentRenderer
    self.paneKeyboardOwner = paneKeyboardOwner
    self.confirmAction = confirmAction
    self.onSessionLayoutChanged = onSessionLayoutChanged
    self.onSessionFocusChanged = onSessionFocusTransition ?? { _ in onSessionFocusChanged?() }
    let initialTabStore = selectedTabStore()
    self.model = initialTabStore.workspaceTabStripModel()
    self.selectedComposerProjection = initialTabStore.selectedTabComposerProjection
    self.selectedSidebarPresentation = Self.sidebarPresentation(of: initialTabStore)
    self.workspaceSwitcherModel = workspaceSwitcherModelProvider()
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
    dispatchWorkspaceAction(request, focusedWindowID: focusedWindowID) {
      request,
      context,
      _ in
      actionDispatcher(request, context)
    }
  }

  public func dispatchWorkspaceAction(
    _ request: ActionRequest,
    confirmation: ActionDispatchConfirmation = .none,
    focusedWindowID: String? = nil,
    actionDispatcher:
      @MainActor @escaping (
        ActionRequest,
        ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    let context = actionContext(focusedWindowID: focusedWindowID)
    let result = actionDispatcher(request, context, confirmation)

    if request.id.rawValue.hasPrefix("workspace_tab.")
      || request.id.rawValue.hasPrefix("workspace.")
    {
      refresh()
      refreshViewMenuAvailability()
    }

    return result
  }

  public func refreshViewMenuAvailability() {
    viewMenuAvailabilityRevision &+= 1
  }

  public func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    selectedTabStore()
      .actionContext(
        focusedWindowID: focusedWindowID,
        workspace: selectedWorkspaceContext(),
        terminalContextProviders: terminalContextProviders()
      )
  }

  public func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    let workspace = workspaceContextForTabID(tabID) ?? selectedWorkspaceContext()
    return (tabStoreForTab(tabID) ?? selectedTabStore()).actionContext(
      tabID: tabID,
      focusedWindowID: focusedWindowID,
      workspace: workspace,
      terminalContextProviders: terminalContextProviders()
    )
  }

  func withComposerSourceAvailability(
    _ sourceIsAvailable: @escaping @MainActor (ComposerSourceComment, WorkspaceTabID) -> Bool
  ) -> Self {
    composerCommentSourceIsAvailable = sourceIsAvailable
    return self
  }

  public func composerProjection(for tabID: WorkspaceTabID) -> WorkspaceTabComposerProjection? {
    _ = composerProjectionRevision
    let workspaceTabStore = tabStoreForTab(tabID) ?? selectedTabStore()
    guard let tab = workspaceTabStore.tabs.first(where: { $0.id == tabID }) else {
      return nil
    }
    return WorkspaceTabComposerProjection(
      workspaceTabID: tab.id,
      composerDraft: tab.composerState.composerDraft,
      presentation: tab.composerState.presentation,
      targetAvailability: workspaceTabStore.composerTargetAvailability(for: tabID),
      unavailableSourceCommentIDs: Set(tab.composerState.composerDraft.sourceComments.filter {
        !composerCommentSourceIsAvailable($0, tabID)
      }.map(\.id))
    )
  }

  public func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    bonsplitSurface(for: selectedTabStore().selectedTabID)
  }

  /// An already-built surface, without activating or creating one.
  func loadedBonsplitSurface(for tabID: WorkspaceTabID) -> BonsplitWorkspaceTabSurface? {
    bonsplitSurfaceRegistry.surface(for: tabID)
  }

  public func bonsplitSurface(for tabID: WorkspaceTabID) -> BonsplitWorkspaceTabSurface? {
    if let surface = bonsplitSurfaceRegistry.surface(for: tabID) {
      surface.setActive(tabID == selectedTabStore().selectedTabID)
      replayPaneKeyboardOwner(on: surface, for: tabID)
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
      applySnapshot: {
        [
          workspaceTabStore,
          onSessionLayoutChanged,
          weak bonsplitSurfaceRegistry,
        ]
        snapshot in
        let result = workspaceTabStore.applyBonsplitLayoutSnapshot(
          snapshot,
          to: tab.id
        )
        if case .applied = result {
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
          onSessionLayoutChanged?()
        }
        return result
      },
      focusPaneContent: {
        [workspaceTabStore, onSessionFocusChanged, weak bonsplitSurfaceRegistry] paneID in
        let previouslyFocusedPaneID = workspaceTabStore.tabs
          .first(where: { $0.id == tab.id })?
          .focusState
          .selectedPaneContentID
        let result = workspaceTabStore.selectPaneContent(paneID, in: tab.id)
        if case .focused = result {
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
          onSessionFocusChanged?(previouslyFocusedPaneID)
        }
        if case .unchanged = result {
          bonsplitSurfaceRegistry?.refreshViewMenuAvailability()
        }
        return result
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
      paneContentRenderer: paneContentRenderer,
      sshProfileDisplayName: sshProfileDisplayName,
      managedSSHCloseState: workspaceTabStore.managedSSHCloseState
    )
    surface.paneOwnerServerID = { [weak self] in self?.paneOwnerServerID }
    surface.openInPopup = { [weak self] in self?.openInPopup($0) }
    surface.setDividerRatio = { [weak self] branch, ratio in
      await self?.arrangement?.setRatio(tab: tabID, branch: branch, ratio: ratio) ?? false
    }
    surface.currentTabRecord = { [workspaceTabStore] in
      workspaceTabStore.tabs.first { $0.id == tabID }
    }
    surface.setActive(tabID == selectedTabStore().selectedTabID)
    bonsplitSurfaceRegistry.register(surface, for: tabID)
    replayPaneKeyboardOwner(on: surface, for: tabID)
    onSurfaceCreated(surface, tabID)
    return surface
  }

  private func replayPaneKeyboardOwner(
    on surface: BonsplitWorkspaceTabSurface,
    for tabID: WorkspaceTabID
  ) {
    guard let paneKeyboardOwner else {
      return
    }
    surface.setKeyboardFocusedPaneContentID(paneKeyboardOwner(tabID))
  }

  func refreshAfterLayoutInstall(
    in workspaceStore: WorkspaceStore,
    previousTabStores: [WorkspaceTabID: WorkspaceTabStore],
    isGraphActive: Bool,
    only: Set<WorkspaceTabID>? = nil
  ) {
    let tabStore = workspaceStore.selectedTabStore
    bonsplitSurfaceRegistry.installRestoredTabs(
      in: workspaceStore.workspaces,
      previousTabStores: previousTabStores,
      activeTabID: isGraphActive ? tabStore.selectedTabID : nil,
      only: only
    )
    refreshModels(from: tabStore)
    refreshViewMenuAvailability()
  }

  public func refresh() {
    let workspaceTabStore = selectedTabStore()
    let selectedTabID = workspaceTabStore.selectedTabID
    let activeTabIDs = Set(workspaceTabStore.tabs.map(\.id))
    bonsplitSurfaceRegistry.transitionSelection(to: selectedTabID, activeTabIDs: activeTabIDs)
    refreshModels(from: workspaceTabStore)
  }

  static func sidebarPresentation(of store: WorkspaceTabStore) -> RightSidebarPresentationState? {
    store.selectedTab.map {
      RightSidebarPresentationState(
        activeMode: $0.sidebarState.activeMode, isVisible: $0.sidebarState.isVisible)
    }
  }

  private func refreshModels(from workspaceTabStore: WorkspaceTabStore) {
    composerProjectionRevision &+= 1
    // Each assignment would invalidate its readers even for an equal value, and refresh runs after
    // every composer keystroke, so only changed models are written.
    let tabStrip = workspaceTabStore.workspaceTabStripModel()
    if model != tabStrip { model = tabStrip }
    let composer = composerProjection(for: workspaceTabStore.selectedTabID)
    if selectedComposerProjection != composer { selectedComposerProjection = composer }
    let sidebar = Self.sidebarPresentation(of: workspaceTabStore)
    if selectedSidebarPresentation != sidebar { selectedSidebarPresentation = sidebar }
    let switcher = workspaceSwitcherModelProvider()
    if workspaceSwitcherModel != switcher { workspaceSwitcherModel = switcher }
  }
}
