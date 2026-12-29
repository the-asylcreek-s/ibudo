import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

/// Names where a pane lives across this Mac's workspaces and every live forwarded graph.
@MainActor
struct PaneAttentionLocator {
  struct Source {
    /// Nil for this Mac.
    var machine: String?
    var workspaces: WorkspaceStore
  }

  var sources: [Source]

  /// Nil once no source holds the pane any more, so a closed pane never shows in the inbox.
  func locate(_ paneID: PaneContentID) -> PaneAttentionLocation? {
    for source in sources {
      guard let owner = source.workspaces.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let workspace = source.workspaces.workspaces.first(where: { $0.id == owner.workspaceID }),
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        let pane = tab.paneContents.first(where: { $0.id == paneID })
      else { continue }
      return PaneAttentionLocation(
        machine: source.machine, workspaceName: workspace.name, tabTitle: tab.actionContextTitle,
        paneTitle: pane.effectiveTitle)
    }
    return nil
  }
}

extension IbudoRuntime {
  func paneAttentionLocator() -> PaneAttentionLocator {
    let machines = Dictionary(
      (remoteServers.snapshot?.servers ?? []).map { ($0.installationID, $0.displayName) },
      uniquingKeysWith: { first, _ in first })
    return PaneAttentionLocator(
      sources: [.init(machine: nil, workspaces: workspaceStore)]
        + remoteServers.liveGraphs.map {
          .init(machine: machines[$0.serverID] ?? $0.serverID, workspaces: $0.workspaceStore)
        })
  }

  /// What the bell and the status-bar count show: only panes that are still in a workspace.
  func paneAttentionInbox(
    store: PaneStatusStore = .shared, bell: BellStore = .shared
  ) -> PaneAttentionInbox {
    PaneAttentionInbox(
      items: store.attentionItems + bell.items, locate: paneAttentionLocator().locate)
  }

  /// True when the displayed server, workspace and tab show the pane. A pane behind another one in
  /// its slot, behind a maximized pane, or behind the floating pane is not shown.
  func isPaneDisplayed(_ paneID: PaneContentID) -> Bool {
    if let floatingPaneID = floatingPane.paneID { return floatingPaneID == paneID }
    return displayedWorkspaces?.selectedTabStore.selectedTab?.isPaneVisible(paneID) == true
  }

  /// True when this Mac's workspace is on screen and no floating pane covers it.
  var showsLocalWorkspace: Bool {
    remoteServers.activeServerID == nil && !floatingPane.coversWindow
  }

  func hasOtherPaneNeedingAttention() -> Bool {
    !paneAttentionInbox().waiting(besides: selectedPaneOnScreen).isEmpty
  }

  func nextPaneNeedingAttention(
    store: PaneStatusStore = .shared, bell: BellStore = .shared
  ) -> PaneContentID? {
    attentionWalk.next(
      in: paneAttentionInbox(store: store, bell: bell), from: selectedPaneOnScreen)
  }

  private var selectedPaneOnScreen: PaneContentID? {
    displayedWorkspaces?.selectedTabStore.selectedTab?.focusState.selectedPaneContentID
  }

  private var displayedWorkspaces: WorkspaceStore? {
    remoteServers.activeServerID == nil ? workspaceStore : remoteServers.activeGraph?.workspaceStore
  }

  /// Shows the pane's workspace and tab, wherever it lives, and gives it the keyboard. Focusing a
  /// finished pane acknowledges it through the existing focus path.
  @discardableResult
  func revealPane(_ paneID: PaneContentID, server: String? = nil) -> ActionDispatchResult {
    // The floating pane is already in front.
    if floatingPane.paneID == paneID {
      return .succeeded(ActionDispatchReceipt(actionID: "pane.reveal"))
    }
    // Pane IDs are unique only within one server, so a named server limits the search to it.
    let local: WorkspaceStore?
    let graphs: [ForwardedWorkspaceGraph]
    switch server.map(remoteServers.workspaceMachine(named:)) {
    case nil: (local, graphs) = (workspaceStore, remoteServers.liveGraphs)
    case .local?: (local, graphs) = (workspaceStore, [])
    case .remote(let graph)?: (local, graphs) = (nil, [graph])
    case .unavailable(let reason)?: return .unavailable(reason)
    }
    // The palette dispatches aimed at the server on screen, so aim the steps at the pane's owner.
    if let owner = local?.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID
    {
      return RemoteServersRuntime.$actionTarget.withValue(.local) {
        revealLocalPane(paneID, workspaceID: owner.workspaceID, tabID: tabID)
      }
    }
    for graph in graphs {
      if let owner = graph.workspaceStore.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID
      {
        return RemoteServersRuntime.$actionTarget.withValue(.forwarded(graph)) {
          revealForwardedPane(paneID, workspaceID: owner.workspaceID, tabID: tabID, in: graph)
        }
      }
    }
    return .unavailable(
      ActionUnavailable(
        reason: "The pane is no longer open.", diagnosticCode: "pane_reveal_target_missing"))
  }

  private func revealLocalPane(
    _ paneID: PaneContentID, workspaceID: WorkspaceID, tabID: WorkspaceTabID
  ) -> ActionDispatchResult {
    let window = "main-window"
    remoteServers.activateLocal()
    let selectedWorkspace = actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace.select", payload: ["workspace_id": .string(workspaceID.rawValue)]),
      context: currentActionContextSnapshot(focusedWindowID: window))
    guard case .succeeded = selectedWorkspace else { return selectedWorkspace }
    let selectedTab = actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select", payload: ["workspace_tab_id": .string(tabID.rawValue)]),
      context: currentActionContextSnapshot(focusedWindowID: window))
    guard case .succeeded = selectedTab else { return selectedTab }
    return focusPaneKeyboardOwner(
      paneID, tabID: tabID, context: currentActionContextSnapshot(focusedWindowID: window),
      reason: .paneFocusAction)
  }

  private func revealForwardedPane(
    _ paneID: PaneContentID, workspaceID: WorkspaceID, tabID: WorkspaceTabID,
    in graph: ForwardedWorkspaceGraph
  ) -> ActionDispatchResult {
    let selectedWorkspace = remoteServers.dispatchSwitcherAction(
      .select(ServerResourceReference(serverID: graph.serverID, resourceID: workspaceID.rawValue)),
      confirmation: .none)
    guard case .succeeded = selectedWorkspace else { return selectedWorkspace }
    let selectedTab = graph.dispatch(
      ActionRequest(
        id: "workspace_tab.select", payload: ["workspace_tab_id": .string(tabID.rawValue)]))
    guard case .succeeded = selectedTab else { return selectedTab }
    return graph.claimFocus(paneID, in: tabID)
  }
}
