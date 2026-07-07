import Foundation
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime

@MainActor
struct InputKeyDeliveryService {
  private let terminalRuntimeRegistry: TerminalRuntimeRegistry

  init(terminalRuntimeRegistry: TerminalRuntimeRegistry) {
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
  }

  func availability(
    _ request: InputSendKeyRequest,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    if let unavailable = Self.unsupportedContext(in: context) {
      return .unavailable(unavailable)
    }

    guard let keyboardOwnerPane = context.keyboardOwnerPane, keyboardOwnerPane.kind.isTerminalLike
    else {
      return .unavailable(Self.contextUnavailable)
    }

    return availability(
      from: terminalRuntimeRegistry.keyAvailability(request.key, to: keyboardOwnerPane.id))
  }

  func sendKey(
    _ request: InputSendKeyRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    if let unavailable = Self.unsupportedContext(in: context) {
      return .unavailable(unavailable)
    }

    guard let keyboardOwnerPane = context.keyboardOwnerPane, keyboardOwnerPane.kind.isTerminalLike
    else {
      return .unavailable(Self.contextUnavailable)
    }

    switch terminalRuntimeRegistry.sendKey(request.key, to: keyboardOwnerPane.id) {
    case .delivered:
      return .succeeded(ActionDispatchReceipt(actionID: "input.send_key"))
    case .unavailable(_, let reason, let diagnosticCode):
      return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
    case .unsupportedKey(_, let key, let diagnosticCode):
      return .unavailable(
        ActionUnavailable(
          reason: "Input key '\(key.normalized)' is unsupported in the focused terminal.",
          diagnosticCode: diagnosticCode
        ))
    case .failed(_, let message, let diagnosticCode):
      return .failed(failure(message, diagnosticCode: diagnosticCode))
    }
  }

  private func availability(from result: TerminalKeyDeliveryResult) -> ActionAvailability {
    switch result {
    case .delivered:
      return .available
    case .unavailable(_, let reason, let diagnosticCode):
      return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: diagnosticCode))
    case .unsupportedKey(_, let key, let diagnosticCode):
      return .unavailable(
        ActionUnavailable(
          reason: "Input key '\(key.normalized)' is unsupported in the focused terminal.",
          diagnosticCode: diagnosticCode
        ))
    case .failed(_, let message, let diagnosticCode):
      return .unavailable(ActionUnavailable(reason: message, diagnosticCode: diagnosticCode))
    }
  }

  private static let contextUnavailable = ActionUnavailable(
    reason: "No focused context can receive key input.",
    diagnosticCode: "input_key_context_unavailable"
  )

  private static func unsupportedContext(in context: ActionContextSnapshot) -> ActionUnavailable? {
    if let modalState = context.modalState {
      return unsupportedContext("modal:\(modalState)")
    }
    if let configState = context.configState {
      return unsupportedContext("config:\(configState)")
    }
    if let keymapState = context.keymapState {
      return unsupportedContext("keymap:\(keymapState)")
    }
    if context.keyboardOwnerPane?.kind.isTerminalLike != true,
      let activePanelMode = context.activePanelMode
    {
      return unsupportedContext("panel:\(activePanelMode.rawValue)")
    }
    if let keyboardOwnerPane = context.keyboardOwnerPane, !keyboardOwnerPane.kind.isTerminalLike {
      return unsupportedContext("pane:\(keyboardOwnerPane.kind.rawValue)")
    }
    return nil
  }

  private static func unsupportedContext(_ summary: String) -> ActionUnavailable {
    ActionUnavailable(
      reason: "Input key delivery is unavailable for \(summary).",
      diagnosticCode: "input_key_unsupported_context"
    )
  }

  private func failure(
    _ message: String,
    diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: "input.send_key",
        domain: .system,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
