import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import Observation

@MainActor
extension WorkspaceTabStore {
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
    ActionContextSnapshot(
      focusedWindowID: focusedWindowID,
      workspaceTab: selectedWorkspaceTabContext(),
      activePanelMode: selectedTab?.sidebarState.activeMode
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

@MainActor
@Observable
public final class WorkspaceTabActionContextProjection {
  public private(set) var model: WorkspaceTabStripModel
  private let workspaceTabStore: WorkspaceTabStore

  public init(workspaceTabStore: WorkspaceTabStore) {
    self.workspaceTabStore = workspaceTabStore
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

  public func refresh() {
    model = workspaceTabStore.workspaceTabStripModel()
  }
}
