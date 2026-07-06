import Foundation
import IbudoCore

public struct InputSendKeyRequest: Equatable, Sendable {
  public let key: InputKeyStroke

  public init(key: InputKeyStroke) {
    self.key = key
  }
}

public struct InputSendKeyActionHandlers: Sendable {
  public let sendKeyAvailability: ActionAvailabilityEvaluator
  public let sendKey: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability:
      @escaping @Sendable (InputSendKeyRequest, ActionContextSnapshot) ->
      ActionAvailability = { _, _ in .available },
    sendKey:
      @escaping @Sendable (InputSendKeyRequest, ActionContextSnapshot) -> ActionDispatchResult
  ) {
    sendKeyAvailability = { request, context in
      guard case .string(let rawKey) = request.payload["key"], let key = InputKeyStroke(rawKey)
      else {
        return .unavailable(
          ActionUnavailable(reason: "Input key is invalid.", diagnosticCode: "input_key_invalid")
        )
      }
      return availability(InputSendKeyRequest(key: key), context)
    }
    self.sendKey = { request, context in
      guard case .string(let rawKey) = request.payload["key"], let key = InputKeyStroke(rawKey)
      else {
        return .failed(Self.failure(request.id, "Input key is invalid.", "input_key_invalid"))
      }

      return sendKey(InputSendKeyRequest(key: key), context)
    }
  }

  public static let unavailable = InputSendKeyActionHandlers(
    availability: { _, _ in .unavailable(unavailableContext()) },
    sendKey: { _, _ in .unavailable(unavailableContext()) }
  )

  public static func descriptors(actions: InputSendKeyActionHandlers) -> [ActionDescriptor] {
    [
      ActionDescriptor(
        id: "input.send_key",
        title: "Send Key",
        category: .system,
        context: .workspace,
        payloadSchema: ActionPayloadSchema(fields: ["key": ActionPayloadField(.string)]),
        sideEffects: [.mutatesExternalState],
        requiresConfirmation: false,
        recordsActivity: false,
        availability: actions.sendKeyAvailability,
        handler: { request, context, _ in actions.sendKey(request, context) }
      )
    ]
  }

  private static func unavailableContext() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No focused context can receive key input.",
      diagnosticCode: "input_key_context_unavailable"
    )
  }

  private static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> ActionDispatchFailure {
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
    )
  }
}
