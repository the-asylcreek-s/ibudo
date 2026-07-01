import Foundation
import IbudoCore

public enum ActionDispatchConfirmation: Equatable, Sendable {
  case none
  case confirmed(ActionConfirmationID)
}

public struct ActionDispatcher: Sendable {
  public let registry: ActionRegistry
  public let availabilityRejectionObserver:
    (@Sendable (ActionRequest, ActionContextSnapshot, ActionUnavailable) -> Void)?

  public init(
    registry: ActionRegistry,
    availabilityRejectionObserver: (
      @Sendable (ActionRequest, ActionContextSnapshot, ActionUnavailable) -> Void
    )? = nil
  ) {
    self.registry = registry
    self.availabilityRejectionObserver = availabilityRejectionObserver
  }

  public func dispatch(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    let descriptor: ActionDescriptor
    let canonicalRequest: ActionRequest
    switch registry.validate(request) {
    case .valid(let success):
      descriptor = success.descriptor
      canonicalRequest = ActionRequest(id: success.canonicalID, payload: request.payload)
    case .invalid(.unknownActionID(let actionID)):
      return .failed(
        Self.failure(
          actionID: actionID,
          message: "Unknown action: \(actionID.rawValue)",
          diagnosticCode: "unknown_action",
          recovery: .needsUserAction
        ))
    case .invalid(let failure):
      return .failed(Self.invalidPayloadFailure(failure))
    }

    switch descriptor.availability(canonicalRequest, context) {
    case .available:
      break
    case .unavailable(let unavailable), .hidden(let unavailable):
      availabilityRejectionObserver?(canonicalRequest, context, unavailable)
      return .unavailable(unavailable)
    }

    if descriptor.requiresConfirmation && !confirmation.isConfirmed {
      return .requiresConfirmation(
        descriptor.confirmationPrompt ?? Self.confirmationPrompt(for: descriptor))
    }

    return descriptor.handler(canonicalRequest, context, confirmation)
  }

  public func availability(_ request: ActionRequest, context: ActionContextSnapshot)
    -> ActionAvailability
  {
    switch registry.validate(request) {
    case .invalid(let failure):
      return .unavailable(Self.invalidPayloadUnavailable(failure))
    case .valid(let success):
      let canonicalRequest = ActionRequest(id: success.canonicalID, payload: request.payload)
      return success.descriptor.availability(canonicalRequest, context)
    }
  }

  public func canDispatch(_ request: ActionRequest, context: ActionContextSnapshot) -> Bool {
    switch availability(request, context: context) {
    case .available:
      return true
    case .unavailable, .hidden:
      return false
    }
  }

  private static func confirmationPrompt(for descriptor: ActionDescriptor)
    -> ActionConfirmationPrompt
  {
    ActionConfirmationPrompt(
      title: descriptor.title,
      message: "Confirm \(descriptor.title)?",
      destructive: isDestructive(sideEffects: descriptor.sideEffects)
    )
  }

  private static func isDestructive(sideEffects: ActionSideEffects) -> Bool {
    sideEffects.contains(.mutatesExternalState)
      || sideEffects.contains(.mutatesConfig)
      || sideEffects.contains(.mutatesSession)
  }

  private static func invalidPayloadFailure(_ failure: ActionRequestValidationFailure)
    -> ActionDispatchFailure
  {
    let message = invalidPayloadMessage(failure)
    return Self.failure(
      actionID: failure.actionID,
      message: message,
      diagnosticCode: "invalid_payload",
      recovery: .needsUserAction,
      domain: diagnosticDomain(for: failure.actionID)
    )
  }

  private static func invalidPayloadUnavailable(_ failure: ActionRequestValidationFailure)
    -> ActionUnavailable
  {
    ActionUnavailable(
      reason: invalidPayloadMessage(failure),
      diagnosticCode: "invalid_payload"
    )
  }

  private static func invalidPayloadMessage(_ failure: ActionRequestValidationFailure) -> String {
    switch failure {
    case .unknownActionID(let actionID):
      return "Unknown action: \(actionID.rawValue)"
    case .unknownPayloadKey(let actionID, let key):
      return "Invalid payload for action: \(actionID.rawValue); unknown payload key: \(key)"
    case .wrongPayloadType(let actionID, let key, let expected):
      return
        "Invalid payload for action: \(actionID.rawValue); expected \(expected.label) for payload key: \(key)"
    case .missingRequiredPayload(let actionID, let key):
      return
        "Invalid payload for action: \(actionID.rawValue); missing required payload key: \(key)"
    }
  }

  private static func failure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String,
    recovery: RecoveryKind,
    domain: DiagnosticDomain = .system
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: domain,
        severity: .error,
        recovery: recovery,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }

  private static func diagnosticDomain(for actionID: ActionID) -> DiagnosticDomain {
    actionID.rawValue.hasPrefix("file_preview.") || actionID.rawValue.hasPrefix("file_tree.")
      ? .fileTree : .system
  }
}

extension ActionDispatchConfirmation {
  fileprivate var isConfirmed: Bool {
    guard case .confirmed = self else {
      return false
    }
    return true
  }
}

extension ActionRequestValidationFailure {
  fileprivate var actionID: ActionID {
    switch self {
    case .unknownActionID(let actionID),
      .unknownPayloadKey(let actionID, _),
      .wrongPayloadType(let actionID, _, _),
      .missingRequiredPayload(let actionID, _):
      return actionID
    }
  }
}

extension ActionPayloadValueType {
  fileprivate var label: String {
    switch self {
    case .string:
      return "string"
    case .number:
      return "number"
    case .bool:
      return "bool"
    case .null:
      return "null"
    }
  }
}
