import Foundation
import IbudoCore

public enum SSHPaneCreationResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct SSHActionHandlers: Sendable {
  public let importOpenSSHConfigAvailability: ActionAvailabilityEvaluator
  public let importOpenSSHConfig:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openNewPaneModalAvailability: ActionAvailabilityEvaluator
  public let openNewPaneModal:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let newPaneAvailability: ActionAvailabilityEvaluator
  public let newPane: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    importOpenSSHConfigAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    importOpenSSHConfig:
      @escaping @MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
      },
    openPicker: @escaping @MainActor @Sendable () throws -> Void,
    createPane: @escaping @MainActor @Sendable (SSHHostIntent) -> SSHPaneCreationResult
  ) {
    self.init(
      availability: availability,
      importOpenSSHConfigAvailability: importOpenSSHConfigAvailability,
      importOpenSSHConfig: importOpenSSHConfig,
      openPicker: openPicker,
      createPane: { intent, _ in createPane(intent) }
    )
  }

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    importOpenSSHConfigAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    importOpenSSHConfig:
      @escaping @MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
      },
    openPicker: @escaping @MainActor @Sendable () throws -> Void,
    createPane:
      @escaping @MainActor @Sendable (SSHHostIntent, ActionContextSnapshot) ->
      SSHPaneCreationResult
  ) {
    self.importOpenSSHConfigAvailability = importOpenSSHConfigAvailability
    self.importOpenSSHConfig = { request, context in
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id,
            "SSH import must start on the main thread.",
            "ssh_off_main_thread"
          ))
      }
      return MainActor.assumeIsolated { importOpenSSHConfig(context) }
    }
    self.openNewPaneModalAvailability = availability
    self.openNewPaneModal = { request, _ in
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id,
            "SSH picker must open on the main thread.",
            "ssh_off_main_thread"
          ))
      }
      do {
        try MainActor.assumeIsolated {
          try openPicker()
        }
        return Self.succeeded(request.id)
      } catch {
        return .failed(Self.failure(request.id, "SSH picker failed.", "ssh_picker_failed"))
      }
    }

    self.newPaneAvailability = availability
    self.newPane = { request, context in
      do {
        let intent = try Self.hostIntent(from: request)
        _ = try SSHArgvBuilder().buildInvocation(for: intent)
        guard Thread.isMainThread else {
          return .failed(
            Self.failure(
              request.id,
              "SSH pane creation must run on the main thread.",
              "ssh_off_main_thread"
            ))
        }
        switch MainActor.assumeIsolated({ createPane(intent, context) }) {
        case .succeeded:
          return Self.succeeded(request.id)
        case .unavailable(let unavailable):
          return .unavailable(unavailable)
        case .failed(let failure):
          return .failed(failure)
        }
      } catch let error as SSHArgvBuilderError {
        return .failed(Self.validationFailure(request.id, error))
      } catch let error as SSHActionPayloadError {
        return .failed(Self.payloadFailure(request.id, error))
      } catch {
        return .failed(Self.failure(request.id, "SSH pane creation failed.", "ssh_pane_failed"))
      }
    }
  }

  public static let unavailable = SSHActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    openPicker: { throw SSHActionPayloadError.unavailable },
    createPane: { _ in .unavailable(unavailableRuntime()) }
  )

  private static func hostIntent(from request: ActionRequest) throws -> SSHHostIntent {
    guard let host = optionalHost(from: request) else {
      throw SSHActionPayloadError.missingHost
    }

    return SSHHostIntent(
      rawHost: host,
      requestedUser: optionalString("user", from: request),
      requestedPort: try optionalPort(from: request)
    )
  }

  private static func optionalString(_ key: String, from request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key] else {
      return nil
    }

    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func optionalHost(from request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload["host"] else {
      return nil
    }
    return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
  }

  private static func optionalPort(from request: ActionRequest) throws -> Int? {
    guard let payload = request.payload["port"] else {
      return nil
    }
    guard
      case .number(let value) = payload,
      value.isFinite,
      let port = Int(exactly: value),
      (1...65_535).contains(port)
    else {
      throw SSHActionPayloadError.invalidPort
    }
    return port
  }

  private static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "SSH runtime is not available.",
      diagnosticCode: "missing_ssh_runtime"
    )
  }

  private static func validationFailure(
    _ actionID: ActionID,
    _ error: SSHArgvBuilderError
  ) -> ActionDispatchFailure {
    switch error {
    case .invalidPort:
      failure(actionID, "SSH port is invalid.", "ssh_invalid_port")
    case .emptyHost, .hostHasBoundaryWhitespace, .optionLikeHost:
      failure(actionID, "SSH host is invalid.", "ssh_invalid_host")
    }
  }

  private static func payloadFailure(
    _ actionID: ActionID,
    _ error: SSHActionPayloadError
  ) -> ActionDispatchFailure {
    switch error {
    case .invalidPort:
      failure(actionID, "SSH port is invalid.", "ssh_invalid_port")
    case .missingHost:
      failure(actionID, "SSH host is required.", "ssh_invalid_host")
    case .unavailable:
      failure(actionID, "SSH runtime is not available.", "missing_ssh_runtime")
    }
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
        domain: .ssh,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

private enum SSHActionPayloadError: Error {
  case missingHost
  case invalidPort
  case unavailable
}
