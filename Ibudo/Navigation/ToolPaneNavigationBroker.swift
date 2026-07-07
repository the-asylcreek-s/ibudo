import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
struct ToolPaneNavigationBroker {
  let moveNvimSplit:
    (PaneContentID, ToolPaneNavigationDirection, ActionContextSnapshot) ->
      ToolPaneNavigationResult
  let moveTmuxPane:
    (PaneContentID, ToolPaneNavigationDirection, ActionContextSnapshot) ->
      ToolPaneNavigationResult
  let focusNvimEdge:
    (PaneContentID, ToolPaneNavigationDirection, ActionContextSnapshot) ->
      ToolPaneNavigationResult
  let selectTmuxEdgePane: (PaneContentID, ToolPaneNavigationDirection) -> ToolPaneNavigationResult
  let focusIbudoPane: (WorkspaceTabID, PaneContentID, ActionContextSnapshot) -> ActionDispatchResult
  let targetEntryContext: (WorkspaceTabID, String?) -> ActionContextSnapshot?
  let traceRecorder: ToolPaneNavigationTraceRecorder

  func focusAdjacent(
    direction: NavigationDirection,
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surface: BonsplitWorkspaceTabSurface
  ) -> ActionDispatchResult {
    let toolDirection = ToolPaneNavigationDirection(direction)
    let actionID = ActionID("pane.focus_\(toolDirection.rawValue)")

    let nvimResult = moveNvimSplit(paneID, toolDirection, context)
    if nvimResult == .handledMovement {
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    }
    if let result = stoppedSourceResult(
      nvimResult,
      failedDiagnostic: .failedNvimRPC,
      actionID: actionID,
      workspaceID: context.workspace?.id,
      workspaceTabID: tabID,
      paneID: paneID,
      direction: toolDirection
    ) {
      return result
    }

    let tmuxResult = moveTmuxPane(paneID, toolDirection, context)
    if tmuxResult == .handledMovement {
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    }
    if let result = stoppedSourceResult(
      tmuxResult,
      failedDiagnostic: .failedTmuxCommand,
      actionID: actionID,
      workspaceID: context.workspace?.id,
      workspaceTabID: tabID,
      paneID: paneID,
      direction: toolDirection
    ) {
      return result
    }

    guard surface.hasAdjacentPane(direction: direction, from: paneID) else {
      traceRecorder.record(
        .unhandledOuterEdge,
        workspaceID: context.workspace?.id,
        workspaceTabID: tabID,
        paneID: paneID,
        direction: toolDirection,
        result: .outerEdge,
        diagnosticCode: ToolPaneNavigationDiagnosticCase.unhandledOuterEdge.rawValue
      )
      return .unavailable(
        ActionUnavailable(
          reason: "Pane focus reached the outer edge.",
          diagnosticCode: ToolPaneNavigationDiagnosticCase.unhandledOuterEdge.rawValue
        ))
    }

    switch surface.focusAdjacentTarget(direction: direction, from: paneID) {
    case .succeeded(let targetPaneID):
      switch focusIbudoPane(tabID, targetPaneID, context) {
      case .succeeded:
        break
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      case .requiresConfirmation(let prompt):
        return .requiresConfirmation(prompt)
      case .failed(let failure):
        return .failed(failure)
      }
      traceRecorder.record(
        .handledIbudoPane,
        workspaceID: context.workspace?.id,
        workspaceTabID: tabID,
        paneID: targetPaneID,
        direction: toolDirection,
        result: .handledMovement
      )
      enterTargetPane(
        paneID: targetPaneID,
        incomingEdge: toolDirection.opposite,
        context: targetEntryContext(tabID, context.focusedWindowID) ?? context
      )
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(reason: "Focus adjacent pane was rejected.", diagnosticCode: code))
    case .unavailable(let code):
      return .unavailable(
        ActionUnavailable(reason: "No adjacent pane is available.", diagnosticCode: code))
    }
  }

  private func enterTargetPane(
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) {
    let tmuxResult = selectTmuxEdgePane(paneID, incomingEdge)
    recordTargetEntryDiagnostic(
      tmuxResult,
      failedDiagnostic: .failedTmuxCommand,
      paneID: paneID,
      incomingEdge: incomingEdge,
      context: context
    )
    let nvimContext =
      tmuxResult == .handledMovement
      ? refreshedTargetEntryContext(from: context) ?? context : context
    recordTargetEntryDiagnostic(
      focusNvimEdge(paneID, incomingEdge, nvimContext),
      failedDiagnostic: .failedNvimRPC,
      paneID: paneID,
      incomingEdge: incomingEdge,
      context: nvimContext
    )
  }

  private func refreshedTargetEntryContext(from context: ActionContextSnapshot)
    -> ActionContextSnapshot?
  {
    guard let tabID = context.workspaceTab?.id else {
      return nil
    }
    return targetEntryContext(tabID, context.focusedWindowID)
  }

  private func recordTargetEntryDiagnostic(
    _ result: ToolPaneNavigationResult,
    failedDiagnostic: ToolPaneNavigationDiagnosticCase,
    paneID: PaneContentID,
    incomingEdge: ToolPaneNavigationDirection,
    context: ActionContextSnapshot
  ) {
    guard
      let diagnosticCase = diagnosticCase(
        for: result,
        failedDiagnostic: failedDiagnostic
      )
    else {
      return
    }
    traceRecorder.record(
      diagnosticCase,
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneID: paneID,
      direction: incomingEdge,
      result: result,
      diagnosticCode: diagnosticCase.rawValue
    )
  }

  private func diagnosticCase(
    for result: ToolPaneNavigationResult,
    failedDiagnostic: ToolPaneNavigationDiagnosticCase
  ) -> ToolPaneNavigationDiagnosticCase? {
    switch result {
    case .handledMovement, .toolEdge, .outerEdge:
      nil
    case .unavailableHelper:
      .unavailableHelper
    case .unavailableEndpoint:
      .unavailableEndpoint
    case .staleRequest:
      .rejectedStaleRequest
    case .sourceMismatch:
      .rejectedSourceMismatch
    case .failedToolAction:
      failedDiagnostic
    }
  }

  private func stoppedSourceResult(
    _ sourceResult: ToolPaneNavigationResult,
    failedDiagnostic: ToolPaneNavigationDiagnosticCase,
    actionID: ActionID,
    workspaceID: WorkspaceID?,
    workspaceTabID: WorkspaceTabID?,
    paneID: PaneContentID,
    direction: ToolPaneNavigationDirection
  ) -> ActionDispatchResult? {
    if let diagnosticCase = diagnosticCase(
      for: sourceResult,
      failedDiagnostic: failedDiagnostic
    ) {
      traceRecorder.record(
        diagnosticCase,
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        direction: direction,
        result: sourceResult,
        diagnosticCode: diagnosticCase.rawValue
      )
    }
    switch sourceResult {
    case .handledMovement, .toolEdge, .outerEdge, .unavailableHelper, .unavailableEndpoint:
      return nil
    case .staleRequest:
      return .unavailable(
        ActionUnavailable(
          reason: "Pane focus source context is stale.",
          diagnosticCode: ToolPaneNavigationDiagnosticCase.rejectedStaleRequest.rawValue
        ))
    case .sourceMismatch:
      return .unavailable(
        ActionUnavailable(
          reason: "Pane focus source context no longer matches.",
          diagnosticCode: ToolPaneNavigationDiagnosticCase.rejectedSourceMismatch.rawValue
        ))
    case .failedToolAction:
      return .failed(
        ActionDispatchFailure(
          message: "Pane focus source movement failed.",
          diagnostic: ActionDispatchDiagnostic(
            actionID: actionID,
            domain: .terminal,
            severity: .error,
            recovery: .retryable,
            message: "Pane focus source movement failed.",
            diagnosticCode: failedDiagnostic.rawValue
          )
        ))
    }
  }
}

extension ToolPaneNavigationDirection {
  fileprivate init(_ direction: NavigationDirection) {
    switch direction {
    case .left:
      self = .left
    case .right:
      self = .right
    case .up:
      self = .up
    case .down:
      self = .down
    }
  }

  fileprivate var opposite: ToolPaneNavigationDirection {
    switch self {
    case .left:
      .right
    case .right:
      .left
    case .up:
      .down
    case .down:
      .up
    }
  }
}
