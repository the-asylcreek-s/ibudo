import IbudoCommands
import IbudoCore

@MainActor
struct AppShellRightSidebarFocusRestorer {
  let focusTransitionCoordinator: FocusTransitionCoordinator?
  let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult

  func restorePaneFocusAfterSidebarClose(
    openedContext: ActionContextSnapshot,
    currentContext: ActionContextSnapshot,
    commandPaletteIsOpen: Bool = false,
    preserveCurrentResponder: Bool = false
  ) {
    guard
      !currentContext.composerFocused,
      !preserveCurrentResponder,
      !commandPaletteIsOpen,
      currentContext.modalState == nil,
      let openedTabID = openedContext.workspaceTab?.id,
      let currentTabID = currentContext.workspaceTab?.id,
      openedTabID == currentTabID,
      let targetPaneID = restoreTargetPaneID(in: currentContext)
        ?? restoreTargetPaneID(in: openedContext)
    else {
      return
    }

    if let focusTransitionCoordinator {
      focusTransitionCoordinator.focusPane(
        targetPaneID,
        context: currentContext,
        reason: .rightSidebarClosed
      )
      return
    }

    _ = dispatchWorkspaceTabAction(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(currentTabID.rawValue),
          "pane_id": .string(targetPaneID.rawValue),
        ]
      )
    )
  }

  private func restoreTargetPaneID(in context: ActionContextSnapshot) -> PaneContentID? {
    context.deliveryTargetPane?.id
      ?? context.selectedPane?.id
      ?? context.keyboardOwnerPane?.id
      ?? context.lastTerminalLikePane?.id
  }
}
