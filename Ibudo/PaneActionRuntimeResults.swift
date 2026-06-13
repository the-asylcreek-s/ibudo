import Bonsplit
import IbudoCommands
import IbudoCore

@MainActor
extension PaneActionHandlers {
  nonisolated static func paneUnavailable(reason: String, diagnosticCode: String)
    -> ActionDispatchResult
  {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
  }

  nonisolated static func paneOffMainThreadFailure(actionID: ActionID) -> ActionDispatchResult {
    missingPayloadFailure(
      actionID: actionID,
      message: "Pane actions must run on the main thread.",
      diagnosticCode: "pane_runtime_off_main_thread"
    )
  }

  nonisolated static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  nonisolated static func directionName(_ direction: NavigationDirection) -> String {
    switch direction {
    case .left:
      return "left"
    case .right:
      return "right"
    case .up:
      return "up"
    case .down:
      return "down"
    }
  }

  nonisolated static func adjacentActionID(
    for prefix: String,
    direction: NavigationDirection
  ) -> ActionID {
    switch direction {
    case .left:
      return ActionID("\(prefix)_left")
    case .right:
      return ActionID("\(prefix)_right")
    case .up:
      return ActionID("\(prefix)_up")
    case .down:
      return ActionID("\(prefix)_down")
    }
  }

  private nonisolated static func missingPayloadFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }
}
