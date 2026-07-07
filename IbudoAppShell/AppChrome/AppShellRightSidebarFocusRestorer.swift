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
      let targetPaneID = restoreTargetPaneID(in: openedContext)
    else {
      return
    }

    if let focusTransitionCoordinator {
      focusTransitionCoordinator.focusPane(
        targetPaneID,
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
          "pane_id": .string(targetPaneID.rawValue),
        ]
      )
    )
  }

  private func restoreTargetPaneID(in context: ActionContextSnapshot) -> PaneContentID? {
    context.deliveryTargetPane?.id
      ?? context.selectedPane?.id
      ?? context.compatibilityFocusedPane?.id
      ?? context.lastTerminalLikePane?.id
  }
}
