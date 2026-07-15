import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoTerminalRuntime

extension IbudoRuntime {
  func toolPaneNavigationBroker() -> ToolPaneNavigationBroker {
    terminalToolRuntimeCoordinator.toolPaneNavigationBroker()
  }

  func moveTmuxPane(
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) async -> ToolPaneNavigationResult {
    await terminalToolRuntimeCoordinator.moveTmuxPane(
      paneID: paneID,
      direction: direction,
      context: context
    )
  }
}

extension TerminalToolRuntimeCoordinator {
  func toolPaneNavigationBroker() -> ToolPaneNavigationBroker {
    ToolPaneNavigationBroker(
      moveNvimSplit: { [weak self] paneID, direction, context in
        self?.navigateNvimSplit(
          kind: .tryMove,
          paneID: paneID,
          direction: direction,
          context: context
        ) ?? .unavailableEndpoint
      },
      moveTmuxPane: { [weak self] paneID, direction, context in
        self?.moveTmuxPaneForBroker(
          paneID: paneID,
          direction: direction,
          context: context
        ) ?? .unavailableEndpoint
      },
      focusNvimEdge: { [weak self] paneID, direction, context in
        self?.navigateNvimSplit(
          kind: .focusEdge,
          paneID: paneID,
          direction: direction,
          context: context
        ) ?? .unavailableEndpoint
      },
      selectTmuxEdgePane: { [weak self] paneID, incomingEdge in
        self?.selectTmuxEdgePaneForBroker(
          paneID: paneID,
          incomingEdge: incomingEdge
        ) ?? .unavailableEndpoint
      },
      focusIbudoPane: { [weak self] tabID, paneID, context in
        guard let self else {
          return .unavailable(
            ActionUnavailable(
              reason: "Pane focus runtime is unavailable.",
              diagnosticCode: "missing_focus_transition_coordinator"
            )
          )
        }
        return focusPaneKeyboardOwner(
          paneID,
          tabID: tabID,
          context: context,
          reason: .paneFocusAction
        )
      },
      targetEntryContext: { [weak self] tabID, focusedWindowID in
        self?.actionContext(tabID: tabID, focusedWindowID: focusedWindowID)
      },
      traceRecorder: ToolPaneNavigationTraceRecorder(
        runtimeTraceRecorder: runtimeTraceRecorder
      )
    )
  }
}
