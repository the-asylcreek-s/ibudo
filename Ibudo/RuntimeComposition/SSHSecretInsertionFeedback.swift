import AppKit
import IbudoCommands
import IbudoCore
import IbudoServices

@MainActor
enum SSHSecretInsertionFeedback {
  static func actionResult(
    _ result: SSHSecretInsertionResult,
    actionID: ActionID
  ) -> ActionDispatchResult {
    switch result.outcome {
    case .inserted:
      .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable:
      unavailableResult(
        outcome: .unavailable,
        reason: "SSH secret insertion is unavailable in the current context. Nothing was delivered."
      )
    case .cancelled:
      unavailableResult(
        outcome: .cancelled,
        reason: "SSH secret insertion was cancelled. Nothing was delivered.")
    case .authenticationDenied:
      unavailableResult(
        outcome: .authenticationDenied,
        reason: "System authentication was denied. Nothing was delivered.")
    case .credentialMissing:
      unavailableResult(
        outcome: .credentialMissing,
        reason: "The saved local credential is missing. Replace it in the SSH profile editor.")
    case .targetChanged:
      unavailableResult(
        outcome: .targetChanged,
        reason: "The SSH target changed before delivery. Nothing was delivered.")
    case .deliveryFailed:
      unavailableResult(
        outcome: .deliveryFailed,
        reason: result.deliveryMayBePartial
          ? "SSH secret delivery may be incomplete. Inspect or clear terminal input before deliberately trying again."
          : "SSH secret delivery did not start. Nothing was delivered.")
    }
  }

  private static func unavailableResult(
    outcome: SSHSecretInsertionOutcome,
    reason: String
  ) -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: reason,
        diagnosticCode: "ssh_secret_insertion_\(outcome.rawValue)"))
  }

  static func targetChangedResult(actionID: ActionID) -> ActionDispatchResult {
    actionResult(
      SSHSecretInsertionResult(outcome: .targetChanged),
      actionID: actionID)
  }

  static func preDispatchTargetChangedResult(
    actionID: ActionID,
    diagnostics: @escaping SSHSecretInsertionDiagnostics.Sink
  ) -> ActionDispatchResult {
    SSHSecretInsertionDiagnostics(sink: diagnostics).recordTargetChanged()
    return targetChangedResult(actionID: actionID)
  }

  static func message(for result: ActionDispatchResult) -> String? {
    switch result {
    case .succeeded:
      "SSH secret inserted without submitting it. Press Enter when ready."
    case .unavailable(let unavailable):
      unavailable.reason
    case .failed:
      "SSH secret insertion could not be completed."
    case .requiresConfirmation:
      nil
    }
  }

  static func announce(_ message: String) {
    NSAccessibility.post(
      element: NSApp,
      notification: .announcementRequested,
      userInfo: [
        .announcement: message,
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }
}
