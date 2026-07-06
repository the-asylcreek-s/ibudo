import IbudoCommands
import IbudoCore

@MainActor
struct AppShellRightSidebarFocusRestorer {
  let focusTransitionCoordinator: FocusTransitionCoordinator?
  let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult

  func restorePaneFocusAfterSidebarClose(
    openedContext: ActionContextSnapshot,
    currentContext: ActionContextSnapshot
  ) {
    guard
      let openedTabID = openedContext.workspaceTab?.id,
      let currentTabID = currentContext.workspaceTab?.id,
      openedTabID == currentTabID,
      let openedFocusedPane = openedContext.focusedPane
    else {
      return
    }

    if let focusTransitionCoordinator {
      focusTransitionCoordinator.focusPane(
        openedFocusedPane.id,
        context: openedContext,
        reason: .rightSidebarClosed
      )
      return
    }

    _ = dispatchWorkspaceTabAction(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(openedTabID.rawValue),
          "pane_id": .string(openedFocusedPane.id.rawValue),
        ]
      )
    )
  }
}
