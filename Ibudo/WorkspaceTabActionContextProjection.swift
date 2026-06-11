import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation

@MainActor
extension WorkspaceTabStore {
  func workspaceTabContext(for id: WorkspaceTabID) -> WorkspaceTabContext? {
    guard let tab = tabs.first(where: { $0.id == id }) else {
      return nil
    }

    return WorkspaceTabContext(
      id: tab.id,
      index: tab.displayIndex,
      title: tab.effectiveTitle
    )
  }

  func selectedWorkspaceTabContext() -> WorkspaceTabContext? {
    guard let selectedTab else {
      return nil
    }

    return WorkspaceTabContext(
      id: selectedTab.id,
      index: selectedTab.displayIndex,
      title: selectedTab.effectiveTitle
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
          title: $0.effectiveTitle,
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
    title: pane.effectiveTitle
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

  return TerminalLikeActionContext(id: pane.id)
}

@MainActor
@Observable
public final class WorkspaceTabActionContextProjection {
  public private(set) var model: WorkspaceTabStripModel
  private let workspaceTabStore: WorkspaceTabStore
  private weak var paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording?
  private var bonsplitSurfaces: [WorkspaceTabID: BonsplitWorkspaceTabSurface] = [:]

  public init(
    workspaceTabStore: WorkspaceTabStore,
    paneLayoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil
  ) {
    self.workspaceTabStore = workspaceTabStore
    self.paneLayoutLifecycleRecorder = paneLayoutLifecycleRecorder
    self.model = workspaceTabStore.workspaceTabStripModel()
  }

  public func dispatchWorkspaceTabAction(
    _ request: ActionRequest,
    focusedWindowID: String? = nil,
    actionDispatcher:
      @MainActor @escaping (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) -> ActionDispatchResult {
    let context = workspaceTabStore.actionContext(focusedWindowID: focusedWindowID)
    let result = actionDispatcher(request, context)

    if request.id.rawValue.hasPrefix("workspace_tab.") {
      refresh()
    }

    return result
  }

  public func actionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    workspaceTabStore.actionContext(focusedWindowID: focusedWindowID)
  }

  public func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    workspaceTabStore.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
  }

  public func selectedBonsplitSurface() -> BonsplitWorkspaceTabSurface? {
    bonsplitSurface(for: workspaceTabStore.selectedTabID)
  }

  public func bonsplitSurface(for tabID: WorkspaceTabID) -> BonsplitWorkspaceTabSurface? {
    if let surface = bonsplitSurfaces[tabID] {
      return surface
    }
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
      reservePane: { [workspaceTabStore] in
        workspaceTabStore.reservePlaceholderPaneIdentity(for: tab.id)
      },
      applySnapshot: { [workspaceTabStore] snapshot, paneContent in
        workspaceTabStore.applyBonsplitLayoutSnapshot(
          snapshot,
          to: tab.id,
          appendingPaneContent: paneContent
        )
      },
      focusPaneContent: { [workspaceTabStore] paneID in
        workspaceTabStore.focusPaneContent(paneID, in: tab.id)
      },
      closePaneContent: { [workspaceTabStore] paneID in
        workspaceTabStore.closePaneContent(paneID, in: tab.id)
      },
      recordIgnoredFocusCallback: { [workspaceTabStore] paneID, selectedSlotID in
        workspaceTabStore.recordIgnoredPaneFocusCallback(
          paneID: paneID,
          in: tab.id,
          selectedSlotID: selectedSlotID
        )
      },
      layoutLifecycleRecorder: paneLayoutLifecycleRecorder
    )
    bonsplitSurfaces[tabID] = surface
    return surface
  }

  public func refresh() {
    model = workspaceTabStore.workspaceTabStripModel()
    let activeTabIDs = Set(workspaceTabStore.tabs.map(\.id))
    bonsplitSurfaces = bonsplitSurfaces.filter { activeTabIDs.contains($0.key) }
  }
}
